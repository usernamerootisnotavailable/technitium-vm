# Variables

## Naming

- Role variables use the role name as a prefix: `technitium_*`, `nginx_*`, `common_*`, `podman_*`.
- Secret variables use `secret_*` and live only in SOPS files.
- VM and Proxmox variables use the `dns_vm_*` and `proxmox_*` prefixes.
- Variable names are identical in development and production.

## Precedence

| Value | Location |
| --- | --- |
| Safe role default | `roles/<role>/defaults/main.yml` |
| Role interface validation | `roles/<role>/meta/argument_specs.yml` |
| Development non-secret data | `inventories/dev/group_vars/` |
| Development secrets and connection data | `inventories/dev/group_vars/all/*.sops.yml` |
| Production non-secret metadata | `inventories/prod/group_vars/` |
| Production secrets and service values | `inventories/prod/group_vars/all/environment.sops.yml` |
| Production connection and VM data | `inventories/prod/group_vars/all/infrastructure.sops.yml` |
| Proxmox token and state passphrase | `tofu/prod.sops.yml` |
| Component versions | Dev, CI, and production `group_vars/dns/versions.yml` |
| CI synthetic values | `inventories/ci/` |

Do not duplicate a value across layers.

## Server-level production values

```yaml
# inventories/prod/group_vars/all/environment.sops.yml
common_firewall_allowed_ssh_cidrs:
  - 198.51.100.0/24
common_admin_users: []

technitium_lan_interface: ens18
technitium_server_address: 192.0.2.10
technitium_firewall_lan_cidrs:
  - 192.0.2.0/24
technitium_firewall_zone: public
technitium_manage_firewall: true
technitium_firewall_allow_dhcp: false

nginx_allowed_cidrs:
  - 198.51.100.0/24
nginx_server_name: dns01.example.com
nginx_tls_mode: letsencrypt
nginx_letsencrypt_email: admin@example.com
nginx_cloudflare_api_token: "{{ secret_cloudflare_dns_api_token }}"
nginx_manage_firewall: true

secret_technitium_admin_password: "__GENERATE_HEX_32__"
secret_cloudflare_dns_api_token: "<REPLACE_WITH_SCOPED_CLOUDFLARE_TOKEN>"
```

The values above use documentation ranges. Real values belong only in the
encrypted production file.

## VM and Proxmox variables

`inventories/prod/group_vars/all/infrastructure.sops.yml`:

| Variable | Notes |
| --- | --- |
| `ansible_host` | Static VM address; must equal `technitium_server_address` |
| `ansible_port` | SSH port, normally `22` |
| `ansible_user` | `ansible` |
| `ansible_ssh_private_key_file` | Optional; prefer the SSH agent |
| `ansible_ssh_common_args` | Host key verification stays enabled |
| `proxmox_node_name` | Proxmox node |
| `proxmox_storage_id` | Datastore for the clone and disks |
| `proxmox_template_vmid` | AL10 template VMID |
| `proxmox_bridge` | Bridge carrying the VLAN |
| `dns_vm_name` | Cloud-init hostname and Proxmox name |
| `dns_vm_cores` | vCPU count |
| `dns_vm_memory_mb` | Dedicated memory |
| `dns_vm_disk_gb` | Root disk size before first boot |
| `dns_vm_cpu_type` | Proxmox CPU type, such as `host` |
| `dns_vm_vlan_id` | Required; integer `1..4094` matching the bridge VLAN |
| `dns_vm_ipv4_prefix_length` | Prefix length `1..32` |
| `dns_vm_ipv4_gateway` | Default gateway |
| `dns_vm_dns_servers` | Comma-separated upstream resolvers; not the VM itself |
| `dns_vm_ssh_public_key` | Injected by cloud-init |
| `dns_vm_start_on_boot` | Proxmox on-boot flag |
| `dns_vm_tags` | Comma-separated Proxmox tags |

## OpenTofu-only variables

`tofu/prod.sops.yml`:

| Variable | Notes |
| --- | --- |
| `proxmox_endpoint` | Proxmox API endpoint |
| `proxmox_api_token_id` | Dedicated token ID |
| `proxmox_api_token_secret` | Token secret |
| `proxmox_insecure` | Skip TLS verification only when required |
| `tofu_state_passphrase` | 64 lowercase hex characters |

## Role variables

### technitium

| Variable | Default | Notes |
| --- | --- | --- |
| `technitium_version` | `15.6.2` | Inventory-owned |
| `technitium_image_digest` | required | Inventory-owned |
| `technitium_admin_password` | required | Bootstrap only |
| `technitium_web_local_addresses` | `[127.0.0.1]` | Must remain loopback |
| `technitium_manage_firewall` | `true` | DNS/DHCP services |
| `technitium_firewall_allow_dhcp` | `false` | Opens UDP 67 |
| `technitium_lan_interface` | required with firewall | Single LAN interface |
| `technitium_server_address` | required with firewall | Private static address |
| `technitium_firewall_lan_cidrs` | `[]` | Validation only |

### nginx

| Variable | Default | Notes |
| --- | --- | --- |
| `nginx_server_name` | required | Public FQDN for Let's Encrypt |
| `nginx_allowed_cidrs` | `[]` | Console administrators |
| `nginx_tls_mode` | `selfsigned` | `selfsigned`, `provided`, or `letsencrypt` |
| `nginx_letsencrypt_email` | `""` | Required for Let's Encrypt |
| `nginx_cloudflare_api_token` | `""` | Scoped token from SOPS |
| `nginx_certbot_version` | `5.10.0` | Pinned |
| `nginx_certbot_dns_cloudflare_version` | `5.10.0` | Pinned |
| `nginx_backend_url` | `http://127.0.0.1:5380` | Must stay loopback |

### podman

| Variable | Default | Notes |
| --- | --- | --- |
| `podman_version` | `6` | Major version assertion |
| `podman_dns_bind_port` | `20053` | Aardvark DNS port |

## Removed variables

These are intentionally not managed by Ansible:

- zones, records, reverse zones
- DHCP scopes, reservations, leases, options
- forwarders and recursion ACLs
- blocklists and apps
- Technitium users, groups, and API tokens
- application log/stat retention
- backups

Configure them in the Technitium web UI.

## Validation

- CIDRs, private addresses, and interface membership are validated by `roles/technitium/filter_plugins/network.py`.
- The Technitium role asserts a single private LAN interface with the default route.
- The Technitium role asserts that `technitium_server_address` equals `ansible_host`.
- OpenTofu validates the VM CIDR and requires `dns_vm_vlan_id` in `1..4094`.
- NGINX asserts Let's Encrypt inputs and rejects internal-only names.
- Roles have `meta/argument_specs.yml`.

## Check mode

Check mode is meaningful after the first convergence. On a blank host, user creation, package installation, container start, and certificates cannot be fully simulated.
