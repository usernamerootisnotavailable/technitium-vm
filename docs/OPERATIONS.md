# Operations

## Health

```bash
make verify-prod
```

Checks:

- Technitium user service active
- API status healthy
- DNS listening on 53
- console loopback-only
- rootless Podman
- low-port sysctl
- DNS firewall service
- DHCP firewall state matching inventory
- NGINX service and certificate material
- HTTPS response through NGINX
- Certbot timer when Let's Encrypt is enabled

## VM lifecycle

The production VM is managed by OpenTofu:

```bash
make tf-plan ENV=prod
make tf-apply ENV=prod
```

Review the plan before apply. A VM rebuild changes the MAC address and may
change the disk; the static address and VLAN come from the encrypted
infrastructure file. Rebuilds do not restore application data, so keep the
external backup current.

If the VLAN or static address changes, update
`inventories/prod/group_vars/all/infrastructure.sops.yml`, then update
`technitium_server_address` in `environment.sops.yml` to match. Run
`make tf-plan ENV=prod` before applying.

## Console access

The Technitium console is bound to `127.0.0.1:5380`. Use the NGINX HTTPS
endpoint from an administrator CIDR, or tunnel it over SSH:

```bash
ssh -L 5380:127.0.0.1:5380 <admin>@dns01
```

Then open `http://127.0.0.1:5380` locally. Do not expose port 5380 directly.

## Application administration

Configure in the Technitium web UI:

- server domain and DNS settings
- forwarders, recursion ACLs, DNSSEC
- zones, records, reverse zones
- DHCP scopes and reservations
- blocklists and apps
- users, groups, API tokens, 2FA

Ansible does not reconcile these settings. For clients on other VLANs, configure
the router DHCP relay to forward to the server address.

## Certificates

Production uses Certbot with Cloudflare DNS-01 and Let's Encrypt.

- credentials: `/etc/letsencrypt/cloudflare.ini`, mode `0600`
- renewal: `certbot-renew.timer`, twice daily
- deploy hook copies the certificate to NGINX and reloads it
- test renewal: `sudo /opt/certbot/bin/certbot renew --dry-run`

No inbound port 80 is required.

## OS updates

```bash
make update-prod
```

This applies security updates, re-converges the host, and verifies it. A reboot
is deferred unless `REBOOT=true` is passed:

```bash
make update-prod REBOOT=true
```

## Technitium image updates

1. Review the Technitium changelog.
2. Take an application backup through the UI or external platform.
3. Update `technitium_version` and `technitium_image_digest` in a dedicated
   change in both development and production version files.
4. Test in development.
5. Apply with `make deploy-prod`.
6. Verify DNS, DHCP, console, and certificates.
7. Keep the previous data directory for rollback.

The on-disk format may migrate on first start. Downgrades are not guaranteed.

## Logs

```bash
journalctl --user-unit technitium.service -n 100 --no-pager
podman logs technitium
ls -l /var/log/technitium/dns
journalctl -u nginx -n 100 --no-pager
journalctl -u certbot-renew.service -n 100 --no-pager
```

Application log and stats retention are configured in the Technitium UI.

## Disk

Watch `/var/lib/technitium` and `/var/log/technitium`. A full disk can break DNS
and DHCP. Disk size is set by `dns_vm_disk_gb` before first boot; growing it
later requires a Proxmox resize and guest filesystem growth.

## Emergency stop

```bash
sudo -u technitium XDG_RUNTIME_DIR=/run/user/$(id -u technitium) \
  systemctl --user stop technitium.service
```

Start it again with `systemctl --user start technitium.service`.
