# Secrets with SOPS and age

## Model

- Secrets and environment values are encrypted with [SOPS](https://getsops.io/)
  3.12 or newer using age recipients.
- Encrypted files are committed to git. Plaintext rendered files are never
  committed.
- Each environment has its own age recipient and private identity.
- The development key must not decrypt production files, and vice versa.
- Decryption happens on the controller. Managed hosts never receive an age key.
- Ansible loads encrypted variables through the `community.sops.sops` vars
  plugin.
- Shared connection, VM, and Proxmox placement values live in an encrypted
  infrastructure file with no credentials. Ansible loads it, and OpenTofu reads
  it through `data "sops_file"`.
- The Proxmox API token and OpenTofu state passphrase live in a separate
  OpenTofu-only file so Ansible never receives them.

## Repository layout

```text
.sops.yaml
inventories/dev/group_vars/all/environment.sops.yml
inventories/dev/group_vars/all/environment.sops.yml.example
inventories/dev/group_vars/all/infrastructure.sops.yml
inventories/dev/group_vars/all/infrastructure.sops.yml.example
inventories/prod/group_vars/all/environment.sops.yml
inventories/prod/group_vars/all/environment.sops.yml.example
inventories/prod/group_vars/all/infrastructure.sops.yml
inventories/prod/group_vars/all/infrastructure.sops.yml.example
tofu/prod.sops.yml
tofu/prod.sops.yml.example
inventories/ci/                              plaintext synthetic values
```

`environment.sops.yml` contains the environment's Ansible service values and
its `secret_*` credentials. `infrastructure.sops.yml` contains connection
details, VM sizing, VLAN, and Proxmox placement values; it must not contain
passwords. Keeping infrastructure separate lets OpenTofu read it without
placing service passwords in state.

`tofu/prod.sops.yml` contains only the Proxmox endpoint/token and the state
encryption passphrase. It is read through an ephemeral SOPS resource and is
never loaded by Ansible.

The plugin only loads files ending in `.sops.yml`, `.sops.yaml`, or
`.sops.json`. An unencrypted file with one of those extensions causes an error.
Templates use the `.example` suffix and are not loaded by the plugin.

## `.sops.yaml`

Add rules per environment before running `make generate`: one for the Ansible
environment file, one for the infrastructure file, and one for the OpenTofu
file.

```yaml
creation_rules:
  - path_regex: ^inventories/dev/.*\.sops\.ya?ml$
    age: age1devrecipient...
  - path_regex: ^tofu/dev\.sops\.ya?ml$
    age: age1devrecipient...
  - path_regex: ^inventories/prod/.*\.sops\.ya?ml$
    age: age1prodrecipient...
  - path_regex: ^tofu/prod\.sops\.ya?ml$
    age: age1prodrecipient...
```

The dev-only tofu rule is optional; provisioning is production-only. Rules are
evaluated in order; the first match wins. Paths are relative to `.sops.yaml`.
The file must be named exactly `.sops.yaml`; SOPS does not auto-discover
`.sops.yml`.

Security review is required for any change to `.sops.yaml`. Adding a recipient
grants that identity read access to every file matching the rule. Never add a
private key.

## Key custody

Generate one age identity per environment:

```bash
mkdir -p ~/.config/sops/age
age-keygen -o ~/.config/sops/age/dev.keys.txt
age-keygen -o ~/.config/sops/age/prod.keys.txt
chmod 600 ~/.config/sops/age/*.keys.txt
```

The command prints the public recipient (`age1...`). Add only the public
recipient to `.sops.yaml`.

- Never store private keys in the repository, an inventory, CI logs, or a
  managed host.
- Never put both environment keys in the default `~/.config/sops/age/keys.txt`;
  use separate files selected by `SOPS_AGE_KEY_FILE`.
- Back up each private key offline. Losing a production key means losing the
  ability to decrypt existing files unless the plaintext is recoverable
  elsewhere.
- Production key access is restricted to operators and the protected GitHub
  `prod` environment.
- Development keys may be shared among developers, but must still remain outside
  the repository.

Local use:

```bash
export SOPS_AGE_KEY_FILE="$HOME/.config/sops/age/dev.keys.txt"
```

Production use:

```bash
export SOPS_AGE_KEY_FILE="$HOME/.config/sops/age/prod.keys.txt"
```

Using the wrong key fails closed during decryption. This is intentional.

## Generating environment files

```bash
make generate ENV=dev DRY_RUN=1
make generate ENV=dev

make generate ENV=prod DRY_RUN=1
make generate ENV=prod
```

The generator:

1. creates `~/.config/sops/age/<env>.keys.txt` when absent;
2. renders the committed `.example` files, replacing `__GENERATE_HEX_*__`
   markers with random values;
3. encrypts to the final `.sops.yml` path using the matching `.sops.yaml` rule;
4. verifies the generated file decrypts with the environment key;
5. refuses to overwrite an existing output.

Edit the encrypted files to replace every `<REPLACE_WITH_...>` placeholder:

```bash
sops inventories/dev/group_vars/all/environment.sops.yml
sops inventories/dev/group_vars/all/infrastructure.sops.yml

sops inventories/prod/group_vars/all/environment.sops.yml
sops inventories/prod/group_vars/all/infrastructure.sops.yml
sops tofu/prod.sops.yml
```

`make generate` uses `scripts/render-example.py`, which never prints generated
values. `scripts/tofu.sh` never prints the state passphrase.

## Cloudflare token

Create a scoped API token:

- permission: `Zone:DNS:Edit`
- zone: the specific public zone used for the console FQDN
- no global API key
- no additional account-wide permissions

The token is rendered to `/etc/letsencrypt/cloudflare.ini` with mode `0600` by
the NGINX/Certbot role. Never pass it on a command line.

## Proxmox token

Create a dedicated API token with permission to allocate and configure VMs and
allocate space on the target datastore. Store only the token ID and secret in
`tofu/prod.sops.yml`. Do not reuse an administrator password or a root token.

## Rotation

### Bootstrap admin password

The Podman secret is used only when Technitium creates its configuration for
the first time. Changing the SOPS value later does not rotate the password
stored in the application.

Rotate the password in the Technitium web UI, then update the encrypted
environment file if the bootstrap secret is still expected to match. The role
does not reconcile application passwords.

### Cloudflare token

1. Create a replacement scoped token in Cloudflare.
2. Update the encrypted production environment file.
3. Re-run the NGINX role or `site.yml`; the credentials file updates.
4. Revoke the old token.
5. Run `certbot renew --dry-run` on the host.

### Proxmox token and state passphrase

1. Create a replacement Proxmox token.
2. Update `tofu/prod.sops.yml` with `sops`.
3. Run `make tf-plan ENV=prod` and confirm no unexpected changes.
4. Revoke the old token.

Rotating `tofu_state_passphrase` requires re-encrypting existing state. Plan the
change with the operator before editing it.

## CI

- CI uses the synthetic `inventories/ci/` inventory and generated ephemeral
  test secrets.
- CI never decrypts production files and never receives a production age key.
- gitleaks scans full history.
- No task may print decrypted values.
