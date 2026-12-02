# Technitium DNS and DHCP Host

Ansible configuration for a single AlmaLinux 10 host running Technitium DNS Server in rootless Podman. The host provides DNS and DHCP to a LAN, and the Technitium web console is published through NGINX over HTTPS with a Let's Encrypt certificate.

Ansible owns installation, server hardening, network exposure, certificate lifecycle, and maintenance updates. OpenTofu creates the production VM from the AL10 template. **Technitium application settings are managed in the web UI**, not in Ansible.

## Current status

| Area | Status |
| --- | --- |
| Repository scaffolding, lint, policy, and documentation | Implemented |
| `common` AlmaLinux 10 baseline | Implemented |
| `podman` rootless runtime | Implemented |
| `technitium` container install and hardening | Implemented |
| `nginx` private HTTPS console proxy | Implemented |
| Certbot with Cloudflare DNS-01 and Let's Encrypt | Implemented |
| Encrypted dev/prod inventories and generation | Implemented |
| OpenTofu VM provisioning | Implemented; fmt, validate, and TFLint pass; no plan/apply run |
| Test-only DHCP proof | Implemented |
| Molecule and full-stack integration tests | Implemented for the container harness |

`site.yml` applies `common`, Podman, Technitium, NGINX, and verification in dependency order.

## Ownership boundary

Ansible manages:

- AlmaLinux baseline, packages, SSH, chrony, journald
- SELinux and firewalld
- rootless Podman and the low-port sysctl
- the pinned Technitium container, bootstrap admin password, and loopback console
- NGINX TLS and Certbot/Cloudflare/Let's Encrypt
- OS security updates and pinned image updates
- health checks and deployment verification

OpenTofu manages:

- the production VM clone, cloud-init identity, static address, VLAN tag, and disk sizing
- encrypted local state

Configured in the Technitium web UI:

- server domain, forwarders, recursion, DNSSEC
- zones, records, reverse zones
- DHCP scopes, options, reservations, leases
- blocklists, apps, users, groups, API tokens
- query logging and stats retention
- migration restore from an existing instance

## Security model

- Technitium runs rootless with `Network=host`.
- The VM has one virtio NIC on one Proxmox VLAN. DHCP clients on other VLANs use the router's DHCP relay.
- Rootless containers cannot bind 53 and 67 without `net.ipv4.ip_unprivileged_port_start=53`. This is a documented, host-wide exception.
- The web console binds to `127.0.0.1:5380`; NGINX terminates TLS on 443.
- The host is supported as a single-interface appliance with a private static address. DNS and DHCP are opened on the LAN firewalld zone. HTTPS is restricted to `nginx_allowed_cidrs`.
- SELinux remains enforcing.
- Production values and secrets are committed only as SOPS ciphertext.
- Backup and disaster recovery are outside this project.

## Supported platform

- AlmaLinux 10 x86_64
- Ansible core 2.22+
- Python 3.12+ on managed hosts
- systemd, SELinux, and firewalld
- Podman 6.x
- Technitium DNS Server 15.6.2, pinned by image digest
- OpenTofu 1.12.12 and TFLint 0.66.0 for VM provisioning
- SOPS 3.12+ with age

## Encrypted inventory

Development and production inventories are committed, but connection data,
service values, and secrets are encrypted with SOPS and age. Plaintext `.example`
files are the templates; `make generate` creates the encrypted files and refuses
to overwrite them.

```bash
make generate ENV=dev DRY_RUN=1
make generate ENV=dev

make generate ENV=prod DRY_RUN=1
make generate ENV=prod
```

Edit the encrypted files with `sops` and replace every `<REPLACE_WITH_...>`
placeholder. See [`docs/SECRETS.md`](docs/SECRETS.md).

## Quick start

On the controller:

```bash
python3 -m venv .venv
. .venv/bin/activate
pip install -r requirements-dev.txt
ansible-galaxy collection install -r requirements.yml -p ./collections

make lint
make syntax

# Development container
make dev-up
make generate ENV=dev
sops inventories/dev/group_vars/all/environment.sops.yml
sops inventories/dev/group_vars/all/infrastructure.sops.yml
make deploy-dev
make verify
```

Development uses self-signed TLS. Production uses Certbot/Cloudflare/Let's
Encrypt.

## Production

Provision the VM first, then converge it:

```bash
export SOPS_AGE_KEY_FILE="$HOME/.config/sops/age/prod.keys.txt"

make generate ENV=prod
sops inventories/prod/group_vars/all/infrastructure.sops.yml
sops inventories/prod/group_vars/all/environment.sops.yml
sops tofu/prod.sops.yml

make tf-check ENV=prod
make tf-plan ENV=prod
make tf-apply ENV=prod

make check-prod
make deploy-prod
make verify-prod
```

Review the plan before apply. The full handoff is in
[`docs/HANDOFF.md`](docs/HANDOFF.md).

## Maintenance and updates

OS security updates:

```bash
make update-prod
# Allow a reboot when needed:
make update-prod REBOOT=true
```

Technitium image updates are explicit: change `technitium_version` and
`technitium_image_digest` in the development, CI, and production version files,
then reconcile. Take an application-level backup through the UI or external
platform before an app version change.

## Documentation

| Document | Purpose |
| --- | --- |
| [`AGENTS.md`](AGENTS.md) | Hard rules for all future work |
| [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) | Topology, decisions, repository layout, security baseline |
| [`docs/VARIABLES.md`](docs/VARIABLES.md) | Variable locations, VM data, and role variables |
| [`docs/SECRETS.md`](docs/SECRETS.md) | SOPS/age workflow, key custody, encrypted inventory |
| [`docs/ENVIRONMENTS.md`](docs/ENVIRONMENTS.md) | dev/prod/CI inventories and promotion |
| [`docs/TOFU.md`](docs/TOFU.md) | OpenTofu provisioning, state encryption, VLAN, handoff |
| [`docs/HANDOFF.md`](docs/HANDOFF.md) | First VM handoff and first Ansible connection |
| [`docs/TESTING.md`](docs/TESTING.md) | Test layers, test-only DHCP proof, real-host gaps |
| [`docs/MIGRATION.md`](docs/MIGRATION.md) | UI-only migration and cutover |
| [`docs/OPERATIONS.md`](docs/OPERATIONS.md) | Updates, certificates, logs, emergency stop |
| [`docs/CONTRIBUTING.md`](docs/CONTRIBUTING.md) | Change workflow and review checklist |
| [`docs/COMPONENTS.md`](docs/COMPONENTS.md) | Component contracts and verified platform data |
| [`docs/components/technitium.md`](docs/components/technitium.md) | Technitium role reference |
| [`docs/components/nginx.md`](docs/components/nginx.md) | NGINX, Certbot, Cloudflare, and Let's Encrypt |

## Non-negotiables

1. No plaintext secrets, private keys, or production data in the repository. Encrypted SOPS files are committed.
2. No unapproved real FQDN, public IP, internal CIDR, or hostname in tracked files.
3. Application configuration is done in the Technitium web UI, not in Ansible.
4. Pin the Technitium image by tag and digest. Pin collections, providers, and tools.
5. Keep SELinux enforcing and firewalld enabled in production.
6. Keep the Technitium console on loopback; only NGINX exposes HTTPS to admin CIDRs.
7. Keep the host on a single interface. The VM NIC carries one VLAN; DHCP relay handles other VLANs.
8. `technitium_firewall_allow_dhcp` opens UDP 67; leave it false until DHCP is intended.
9. Every change must be idempotent, linted, tested, and documented.

## License

MIT. See [`LICENSE`](LICENSE).
