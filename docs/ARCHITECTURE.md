# Architecture

## Purpose

This repository configures one AlmaLinux 10 host as a Technitium DNS and DHCP
server. Technitium runs in rootless Podman with host networking. The host may
sit on a services VLAN while a router DHCP relay forwards client requests from
other VLANs.

Ansible owns installation, hardening, network exposure, TLS, and maintenance.
OpenTofu creates the production VM. Technitium application settings are managed
in the web UI.

## Locked decisions

| Decision | Choice | Consequence |
| --- | --- | --- |
| Secret management | SOPS + age, encrypted files in git | Plaintext never enters the repository or CI |
| Production inventory | Encrypted files under `inventories/prod/` | Connection data and secrets are committed only as ciphertext |
| VM provisioning | OpenTofu + `bpg/proxmox` | One production VM per environment; dev stays a container |
| Topology | One DNS/DHCP host | No clustering or multi-host orchestration |
| Runtime | Rootless Podman + Quadlet | No Docker daemon; service user owns the container |
| DHCP networking | Host network + router relay | Clients on other VLANs reach the server through the relay |
| Host network layout | Single interface with default route and a VLAN tag | No multi-homed host; the VM NIC carries one VLAN |
| Low ports | `net.ipv4.ip_unprivileged_port_start=53` | Documented host-wide security exception |
| Console exposure | NGINX HTTPS on administrator CIDRs | Technitium console stays loopback-only |
| TLS | Certbot + Cloudflare DNS-01 + Let's Encrypt | No inbound port 80; public DNS name required |
| Application configuration | Technitium web UI | Ansible does not manage zones, records, or DHCP scopes |
| Migration | UI restore | No import automation in this repository |
| Backups | Out of scope | Handled by the external platform |

These decisions require an explicit architecture review to change.

## Topology

```text
      client VLAN                         services VLAN
  DHCP 67/UDP, DNS 53/UDP+TCP                │
            │                               │
      ┌─────▼─────┐   DHCP relay            │
      │  router   ├─────────────────────────┤
      └───────────┘                         │
                                  ┌─────────▼──────────┐
                                  │   firewalld        │
                                  │  dns, dhcp, 443    │
                                  └─────────┬──────────┘
                                            │
                                  ┌─────────▼──────────────────────────┐
                                  │        dns01 (AlmaLinux 10)        │
                                  │                                    │
                                  │  rootless Podman, host network     │
                                  │    Technitium                       │
                                  │      53/tcp,udp  DNS                │
                                  │      67/udp      DHCP via relay     │
                                  │      127.0.0.1:5380 console         │
                                  │                                    │
                                  │  nginx + Certbot                   │
                                  │      443/tcp     console TLS        │
                                  │                                    │
                                  │  local disk                         │
                                  │    /var/lib/technitium              │
                                  │    /var/log/technitium              │
                                  └────────────────────────────────────┘
                                            ▲
                                            │ HTTPS + administrator CIDRs
                                         admin browser
```

- The VM has one virtio NIC tagged with `dns_vm_vlan_id`.
- Client broadcasts do not cross VLANs. The router's DHCP relay forwards
  requests to `dns01`; the host does not need a second interface.
- DNS clients may use the server directly or through the router, depending on
  the LAN policy.
- NGINX listens on 443 and proxies only to `127.0.0.1:5380`.
- The Technitium console must never bind a non-loopback address.
- There is no high availability. A host loss takes DNS and DHCP down. The
  external platform owns backup and recovery.

## Ansible and application boundary

Ansible bootstraps the container with:

- the bootstrap admin password
- loopback web binding
- the HTTP port used by NGINX
- Technitium HTTPS disabled
- the persistent log directory

These environment variables are read by Technitium only when it creates its
configuration for the first time. Ansible does not reconcile them afterward.

All other settings are made in the web UI:

- server domain
- forwarders, recursion ACLs, DNSSEC
- zones, records, reverse zones
- DHCP scopes, reservations, leases
- blocklists, apps, users, groups, API tokens
- query logging and stats retention

## Repository layout

```text
ansible.cfg                 Controller behavior and default development inventory
roles/technitium/filter_plugins/  CIDR and private-address validation
requirements.yml            Pinned Ansible collections
requirements-dev.txt        Pinned lint and test tooling
site.yml                    Full host convergence
playbooks/                  Per-role, verification, update, and test playbooks
roles/                      common, podman, technitium, nginx
inventories/dev/            Development container plus encrypted connection data
inventories/prod/           Production inventory and encrypted environment data
inventories/ci/             Synthetic plaintext inventory for CI checks
tofu/                       OpenTofu VM provisioning, state encryption, docs
scripts/                    Generation, dev, integration, tofu, and policy tooling
docker/dev/                 AlmaLinux 10 systemd development image
docs/                       Normative project documentation
```

`inventories/<env>/group_vars/all/environment.sops.yml` holds environment
values and `secret_*` credentials. `infrastructure.sops.yml` holds connection,
VM, and Proxmox placement values with no credentials. `tofu/prod.sops.yml`
holds the Proxmox API token and the state passphrase and is never loaded by
Ansible. See [`SECRETS.md`](SECRETS.md).

## VM provisioning

`tofu/` creates the production VM from the AL10 base-image template. It sets the
logical VM name, static address, VLAN tag, DNS servers, SSH public key, CPU,
memory, and disk size through cloud-init. The base image supplies the `ansible`
account, its passwordless sudo rule, and the guest agent. Ansible then applies
`site.yml`.

OpenTofu state is local and encrypted with a PBKDF2/AES-GCM passphrase from
`tofu/prod.sops.yml`. Shared VM and placement values live in
`inventories/prod/group_vars/all/infrastructure.sops.yml`; the Proxmox API token
is read through an ephemeral SOPS resource and never enters state. See
[`TOFU.md`](TOFU.md) and [`HANDOFF.md`](HANDOFF.md).

## Playbook flow

`site.yml` imports, in order:

1. `common` — baseline, access, time, firewall, journald, SELinux
2. `podman` — pinned major runtime and Aardvark DNS port
3. `technitium` — service account, sysctl, secret, Quadlet, firewall, health
4. `nginx` — HTTPS console proxy and certificate lifecycle
5. `verify` — observable health checks

The update playbook and test-only DHCP proof are separate.

## Rootless design

- Service account `technitium` has no login shell and owns the data directories.
- User Quadlet lives in `~/.config/containers/systemd/technitium.container`.
- The role starts `user@<uid>.service` explicitly, so the service manager exists
  even in a container without logind.
- The container uses `Network=host`, a read-only root filesystem, no
  capabilities, no-new-privileges, and a Podman secret for the bootstrap admin
  password.
- Container UID 0 is mapped to the unprivileged `technitium` host user by
  Podman. It is not host root.

### Low-port exception

Rootless containers cannot bind ports 53 and 67 in the host network namespace.
`CAP_NET_BIND_SERVICE` inside the container does not help because capabilities
are namespaced and the host network namespace belongs to the initial user
namespace. The role therefore sets:

```text
net.ipv4.ip_unprivileged_port_start=53
```

This allows any local unprivileged process to bind ports 53 through 1023. The
host must remain a dedicated appliance. The exception is implemented only in
the technitium role and enforced by the policy script.

## Firewall model

- Single interface with the default route; the Proxmox NIC carries one VLAN.
- The default firewalld zone is the server's LAN zone.
- `dns` is allowed as a service.
- `dhcp` is allowed only when `technitium_firewall_allow_dhcp` is true. Relay
  traffic arrives on the same interface and zone.
- HTTPS is allowed only from `nginx_allowed_cidrs`.
- SSH is allowed only from `common_firewall_allowed_ssh_cidrs`.
- The role asserts that the server address is private and on the LAN interface
  with the default route. It does not support public or multi-homed exposure.

## TLS

- Production uses Certbot with the Cloudflare DNS plugin and Let's Encrypt.
- The public FQDN, account email, and scoped Cloudflare token are supplied by
  the encrypted production environment file.
- The certificate is issued only when missing and renewed twice daily.
- NGINX reloads through a deploy hook.
- Development and CI use self-signed certificates.

## Security baseline

- SELinux stays enforcing.
- firewalld default-denies inbound traffic.
- The Technitium console is loopback-only.
- Podman is rootless; the container has no capabilities and uses a read-only
  rootfs.
- Secrets are decrypted on the controller and masked in Ansible output.
- Production data and secrets are committed only as SOPS ciphertext.
- CI uses the synthetic `inventories/ci/` inventory and never decrypts
  production files.
- API automation is limited to the test-only DHCP proof.

## Scope and risks

- **Single point of failure:** one host per environment. External backup and
  recovery are required.
- **Rootless sysctl:** host-wide low-port change. Acceptable only on a dedicated
  appliance.
- **Single interface:** no support for public or multi-homed exposure without a
  dedicated-zone architecture change.
- **DHCP relay dependency:** a missing or misconfigured relay breaks DHCP for
  clients on other VLANs.
- **Application settings:** not version-controlled by Ansible. Change control
  for zones, scopes, and users is operational or external.
- **Real-host verification:** SELinux, firewalld, DHCP relay behavior, and
  Certbot DNS-01 require a real AL10 host.
- **No HA:** DNS and DHCP stop when the host stops.

## Adding a service

1. Verify the vendor supports AlmaLinux 10 and add the source to
   `docs/COMPONENTS.md`.
2. Pin the version and checksum in the development, CI, and production
   inventories.
3. Create the role contract and argument specs.
4. Add the Molecule scenario and verification tasks.
5. Add the playbook and import it into `site.yml` before verification.
6. Add firewall, TLS, and health requirements to the component document.
7. Update `README.md` status and the component table.
