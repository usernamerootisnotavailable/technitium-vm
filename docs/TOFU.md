# OpenTofu VM provisioning

## Purpose

`tofu/` creates the production DNS/DHCP VM from the AL10 base-image template,
then hands it to Ansible for configuration. The OpenTofu layer only creates the
VM, cloud-init identity, network settings, VLAN tag, and disk sizing. It does
not install or configure services.

Provisioning is **production only**. Development remains the disposable
AlmaLinux 10 container described in `docker/dev/`. A dev Proxmox workspace would
point at `127.0.0.1:2222`, which is not a real VM.

The base-image contract is in the
[AL10 base image repository](https://github.com/usernamerootisnotavailable/AL10-base-image):
`ansible` is the cloud-init user, password login is disabled, the SSH key is
injected per clone, the template uses OVMF/q35/virtio-scsi-single, and the root
filesystem grows on first boot.

## Pinned versions

| Tool | Version |
|---|---|
| OpenTofu | `1.12.12` |
| `bpg/proxmox` | `0.124.0` |
| `carlpett/sops` | `1.4.1` |
| TFLint | `0.66.0` |

Provider selections and checksums are committed in
`tofu/.terraform.lock.hcl`. OpenTofu itself and TFLint are pinned in the
Makefile and CI.

## Layout

```text
tofu/
  versions.tf
  providers.tf
  main.tf
  outputs.tf
  .tflint.hcl
  .terraform.lock.hcl
  prod.sops.yml
  prod.sops.yml.example
  terraform.tfstate.d/          local, gitignored
```

`tofu/prod.sops.yml` contains only:

- `proxmox_endpoint`
- `proxmox_api_token_id`
- `proxmox_api_token_secret`
- `proxmox_insecure`
- `tofu_state_passphrase`

It is read through `ephemeral "sops_file"`, so the token and passphrase are not
written to state. The state passphrase must be 64 lowercase hex characters;
`scripts/tofu.sh` rejects anything else before building `TF_ENCRYPTION`.

Shared VM and placement values are in
`inventories/prod/group_vars/all/infrastructure.sops.yml`. That file contains
no passwords. Ansible loads it normally, and OpenTofu reads it through
`data "sops_file"`:

- `ansible_host`, `ansible_port`, `ansible_user`, SSH connection paths
- `proxmox_node_name`, `proxmox_storage_id`, `proxmox_template_vmid`,
  `proxmox_bridge`
- `dns_vm_name`, `dns_vm_cores`, `dns_vm_memory_mb`, `dns_vm_disk_gb`,
  `dns_vm_cpu_type`
- `dns_vm_vlan_id`, `dns_vm_ipv4_prefix_length`, `dns_vm_ipv4_gateway`,
  `dns_vm_dns_servers`
- `dns_vm_ssh_public_key`, `dns_vm_start_on_boot`, `dns_vm_tags`

`dns_vm_name` is also the cloud-init hostname. Keep it equal to the logical
hostname (`dns01`).

`dns_vm_vlan_id` is the VLAN tag on the VM network device. It must be an
integer from 1 to 4094 and match the VLAN configured on the Proxmox bridge.

`ansible_host` is the VM address. It must equal `technitium_server_address` in
`inventories/prod/group_vars/all/environment.sops.yml`. The OpenTofu checks
validate the CIDR and VLAN; the Ansible role asserts the address match.

Upstream `dns_vm_dns_servers` must not include the VM's own address. cloud-init
resolves the guest agent and package endpoints before Technitium starts.

## State and workspaces

- The only provisioned workspace is `prod`.
- The local backend stores state under `tofu/terraform.tfstate.d/prod/`.
- State and plan files are encrypted with OpenTofu native encryption using
  `aes_gcm`, with a PBKDF2 key derived from `tofu_state_passphrase`.
- `enforced = true` is set in `versions.tf`. OpenTofu refuses to write plaintext
  state or plan data if `TF_ENCRYPTION` is missing.
- `scripts/tofu.sh` decrypts the passphrase from `tofu/prod.sops.yml` and builds
  `TF_ENCRYPTION` in memory for `plan` and `apply`. It never prints the
  passphrase.
- Init and validate do not need the real passphrase. They use a throwaway
  in-memory passphrase because the module enforces encryption; no state is
  written by those commands.
- State files, plan files, and `.terraform/` are gitignored. The provider lock
  file is committed.

## Commands

All commands require `ENV`. Only `prod` may plan or apply:

```bash
make tf-init ENV=prod
make tf-fmt ENV=prod
make tf-validate ENV=prod
make tf-lint ENV=prod
make tf-check ENV=prod
make tf-plan ENV=prod
make tf-apply ENV=prod
```

`make tf-init` downloads the pinned providers and writes or updates
`.terraform.lock.hcl`. `make tf-plan` selects or creates the `prod` workspace and
requires the production age key, `tofu/prod.sops.yml`, and
`inventories/prod/group_vars/all/infrastructure.sops.yml`. `make tf-apply` runs
interactively; review the plan first.

The underlying wrapper also accepts arguments:

```bash
./scripts/tofu.sh prod plan -out=prod.tfplan
./scripts/tofu.sh prod apply prod.tfplan
```

## First-run sequence

See [`docs/HANDOFF.md`](HANDOFF.md) for the full first-VM handoff, including the
first Ansible connection as `ansible`.

1. Create the AL10 template VM in Proxmox and record its VMID.
2. Create a Proxmox API token with permission to allocate and configure VMs and
   allocate space on the target datastore. Put the endpoint and token in
   `tofu/prod.sops.yml` with `sops`.
3. Run `make generate ENV=prod`, then edit the encrypted files:
   - `inventories/prod/group_vars/all/infrastructure.sops.yml`
   - `inventories/prod/group_vars/all/environment.sops.yml`
   - `tofu/prod.sops.yml`
4. Run `make tf-init ENV=prod`, then `make tf-plan ENV=prod`. Review the plan.
5. Run `make tf-apply ENV=prod`.
6. Wait for the VM to boot and accept SSH as `ansible`.
7. Populate the controller `known_hosts` with `ssh-keyscan` on first boot. Do not
   copy host keys from the template; the image regenerates them.
8. Run `ansible-playbook -i inventories/prod/hosts.yml site.yml` and
   `playbooks/verify.yml`.

The OpenTofu resource sets the VM disk size before first boot, so cloud-init can
grow the root filesystem. The guest agent is enabled, but the provider does not
wait for it to report an address; the handoff waits for SSH instead.

## VLAN and cross-VLAN DHCP

The VM network device is tagged with `dns_vm_vlan_id`. It usually sits on an
infrastructure or services VLAN, not the client VLAN.

DHCP clients discover the server through the router's DHCP relay. The relay
forwards requests to `dns01` across VLANs. The Proxmox bridge does not need to
carry client broadcast traffic, and the host does not need a second interface.

Keep the relay source reachable through the firewalld zone that carries
`technitium_lan_interface`. `technitium_firewall_allow_dhcp` still controls UDP
67; leave it false until DHCP is intended.

## Verification status

- `tofu fmt -check`, `tofu validate`, and TFLint pass.
- CI runs init, format, validate, and lint with a throwaway encryption
  passphrase.
- A scratch plan with synthetic encrypted values validated the module, the
  `sops_file` data sources, ephemeral credentials, the required VLAN check, and
  encrypted plan output.
- The Ansible role asserts that `technitium_server_address` equals
  `ansible_host`.
- No real plan or apply is run against a Proxmox endpoint.
- No state file is committed.

## Troubleshooting

| Symptom | Check |
|---|---|
| `OpenTofu v1.12.12 is required` | Install the pinned binary or set `TOFU_BIN` |
| `Age key not found` | Set `SOPS_AGE_KEY_FILE` or create the production key |
| `OpenTofu secret file not found` | Run `make generate ENV=prod` |
| `OpenTofu infrastructure file not found` | Run `make generate ENV=prod` |
| `tofu_state_passphrase must be 64 lowercase hex characters` | Recreate the value with `sops` |
| Provider authentication fails | Proxmox endpoint, token ID/secret, token permissions, and `proxmox_insecure` |
| Clone cannot find the template | `proxmox_template_vmid`, node, and storage ID |
| VM has no network after apply | Check `dns_vm_vlan_id` matches the bridge VLAN and is between 1 and 4094 |
| Root filesystem is not resized | The disk size must be set before the first boot |
| SSH host key mismatch | Re-run `ssh-keyscan` after the first boot |
