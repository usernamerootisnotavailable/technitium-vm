# Environments

## Principles

- Development and production use the same roles, playbooks, variable names, and
  task order.
- Only encrypted inventory data, credentials, endpoints, VLAN IDs, and
  documented capability flags differ.
- Roles never branch on environment name, hostname, IP, or inventory path.
- Connection data and secrets are committed only as SOPS ciphertext.
- CI uses a separate synthetic plaintext inventory and never decrypts
  production files.

## Development

`inventories/dev/` targets the disposable AlmaLinux 10 systemd container. The
plaintext files are metadata and capability flags. The encrypted files hold the
connection details and the bootstrap password.

- SSH on `127.0.0.1:2222`
- time management, firewalld, and SELinux enforcement disabled
- self-signed NGINX TLS
- no Technitium application configuration
- test-only DHCP proof creates and removes a temporary scope through the API
- no OpenTofu workspace; provisioning is production-only

## Production

`inventories/prod/` is a committed, encrypted inventory:

```text
inventories/prod/
├── hosts.yml                                   plaintext host shell
├── host_vars/dns01/main.yml                    plaintext overrides
├── group_vars/all/main.yml                     plaintext metadata and flags
├── group_vars/all/environment.sops.yml         encrypted values and secrets
├── group_vars/all/infrastructure.sops.yml      encrypted connection and VM data
├── group_vars/dns/main.yml                     plaintext wiring
└── group_vars/dns/versions.yml                 plaintext pins
```

Create the encrypted files with:

```bash
make generate ENV=prod
sops inventories/prod/group_vars/all/environment.sops.yml
sops inventories/prod/group_vars/all/infrastructure.sops.yml
sops tofu/prod.sops.yml
```

Production characteristics:

- real AlmaLinux 10 VM created by OpenTofu
- single interface with the default route
- one required Proxmox VLAN tag (`dns_vm_vlan_id`)
- private static address matching `ansible_host` and
  `technitium_server_address`
- SELinux enforcing
- firewalld enabled
- SSH restricted to explicit source CIDRs
- DNS on the server's LAN zone
- DHCP only when enabled; clients on other VLANs use the router's DHCP relay
- HTTPS restricted to console administrator CIDRs
- Certbot with Cloudflare DNS-01 and Let's Encrypt
- application settings configured in the web UI

`dns_vm_dns_servers` must list upstream resolvers, not the VM's own address.
cloud-init needs DNS before Technitium starts.

## CI inventory

`inventories/ci/` is a synthetic plaintext inventory for lint, syntax, Molecule,
and integration. It uses loopback for the container connection and reserved
documentation ranges for values that must be syntactically valid. Test secrets
are generated at runtime and passed with `--extra-vars`. Never place real
addresses, CIDRs, domains, or credentials in this directory.

## Capability flags

| Flag | Dev | Prod | Purpose |
| --- | --- | --- | --- |
| `common_manage_time` | false | true | Chrony management |
| `common_firewall_enabled` | false | true | firewalld |
| `common_require_selinux` | false | true | SELinux assertion |
| `technitium_manage_firewall` | false | true | DNS/DHCP services |
| `technitium_firewall_allow_dhcp` | false | operator | Open UDP 67 |
| `nginx_tls_mode` | selfsigned | letsencrypt | Certificate source |

These flags describe container capabilities, not environment branches. They
must never be used to bypass a failing security task in production.

## Running production

```bash
export SOPS_AGE_KEY_FILE="$HOME/.config/sops/age/prod.keys.txt"
make check-prod
make deploy-prod
make verify-prod
```

The controller needs the production age private key and SSH access. The
encrypted inventory is safe to commit; plaintext decrypted output is not.

## Promotion

1. Run `make lint`, `make syntax`, and the affected Molecule scenario.
2. Run full integration on the development container.
3. Run `make tf-check ENV=prod` and review the production plan.
4. Review the encrypted production diff and the decrypted values locally.
5. Run `make check-prod`.
6. Apply during an approved window.
7. Run `make verify-prod`.
8. Configure or adjust application settings in the Technitium UI.
