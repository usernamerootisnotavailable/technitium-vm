# Migration

Migration and application restore are performed through the Technitium web UI.
Ansible does not restore zones, records, DHCP scopes, users, or settings.

## Goal

Move an existing Technitium 15.x instance to the new AlmaLinux 10 host while
preserving DNS and DHCP data, then cut over the address and relay.

## Before migration

1. Record the old version.
2. Create a backup through the old Technitium console.
3. Store the archive outside the repository; it contains DNSSEC and TSIG keys.
4. Decide whether the new host will reuse the old IP. The supported plan is to
   build on a temporary static address and move to the old address at cutover.
5. Confirm the old DHCP server can be taken offline during the window.
6. Generate and edit the encrypted production inventory:

   ```bash
   make generate ENV=prod
   sops inventories/prod/group_vars/all/infrastructure.sops.yml
   sops inventories/prod/group_vars/all/environment.sops.yml
   sops tofu/prod.sops.yml
   ```

## Build the new host

```bash
make tf-check ENV=prod
make tf-plan ENV=prod
make tf-apply ENV=prod
make check-prod
make deploy-prod
```

Keep `technitium_firewall_allow_dhcp: false` until cutover. Do not configure
DHCP scopes in the UI yet.

## Restore through the UI

1. Open the console through NGINX from an administrator network.
2. Set the Technitium server domain.
3. Use the Technitium Restore Settings function with the backup archive.
4. Select the data you need: zones, DHCP scopes, apps, blocklists, and
   allowed/blocked zones.
5. Do not restore authentication or web service settings unless you have a
   specific reason; Ansible and the new host own the bootstrap credentials and
   the loopback web binding.
6. Keep every restored DHCP scope disabled.
7. Verify sample zones, records, DNSSEC state, scopes, and reservations.

## Cutover to the old IP

1. Take a final backup of the old instance.
2. Disable the old DHCP server and its relay target.
3. Power off the old instance.
4. Update the production infrastructure file with the old static address,
   `ansible_host`, gateway, and VLAN; update `technitium_server_address` to
   match.
5. Run `make tf-plan ENV=prod`, review, then `make tf-apply ENV=prod`.
6. Run `site.yml` and verify DNS listen endpoints and the private address.
7. In the Technitium UI, confirm the DHCP scope matches the new static
   interface.
8. Point the router DHCP relay at the new address.
9. Set `technitium_firewall_allow_dhcp: true` in the encrypted environment file.
10. Run `make deploy-prod`.
11. Enable the DHCP scope in the UI.
12. Renew a real client lease on a relayed VLAN and verify DNS.
13. Keep the old host and final archive as cold standby.

Changing the host IP may terminate the Ansible SSH connection. Use console or
IPMI access, a management interface, or reconnect using the new address.

## Rollback

1. Point the relay back at the old server.
2. Power off the new host.
3. Power on the old host.
4. Re-enable old DHCP.
5. Verify clients renew.
6. Keep the new host powered off until the failure is understood.

Do not run both DHCP servers on the same L2 segment.
