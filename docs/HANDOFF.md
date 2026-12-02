# First VM handoff

This is the sequence from a fresh Proxmox VM to the first Ansible convergence.

## Before apply

1. Create the AL10 template and record its VMID.
2. Create a Proxmox API token scoped to VM allocation and the target datastore.
3. Generate the encrypted files and replace every placeholder:

   ```bash
   make generate ENV=prod
   sops inventories/prod/group_vars/all/infrastructure.sops.yml
   sops inventories/prod/group_vars/all/environment.sops.yml
   sops tofu/prod.sops.yml
   ```

4. Confirm `ansible_host` and `technitium_server_address` are the same address.
5. Run `make tf-check ENV=prod`, then `make tf-plan ENV=prod`. Review the plan.

## Apply and wait

```bash
make tf-apply ENV=prod
```

The VM disk is sized before first boot, and cloud-init grows the root
filesystem. The guest agent is enabled, but OpenTofu does not wait for it to
report an address.

Wait until SSH accepts the `ansible` user. The first boot may take several
minutes while cloud-init runs.

## Host key

The template regenerates SSH host keys, so do not copy them. After the VM is
reachable, scan the address from the encrypted infrastructure file:

```bash
ssh-keyscan <address> >> ~/.ssh/known_hosts
```

Do not disable host key verification. If the address changes, remove the old
entries and scan again.

## First convergence

```bash
ansible-playbook -i inventories/prod/hosts.yml site.yml --check --diff
ansible-playbook -i inventories/prod/hosts.yml site.yml
ansible-playbook -i inventories/prod/hosts.yml playbooks/verify.yml
```

`technitium_firewall_allow_dhcp` stays false until the router relay and the
DHCP scopes are ready. Enable it in the encrypted environment file and
re-converge when DHCP should serve clients.

## After first boot

1. Confirm SELinux is enforcing and recent AVCs are clean.
2. Confirm the console is loopback-only and reachable through NGINX from the
   administrator CIDR.
3. Confirm the certificate path: self-signed in development, Let's Encrypt in
   production.
4. Configure Technitium settings, zones, and DHCP scopes in the web UI.
5. Record the relay address and client VLANs in the external operations
   documentation.
