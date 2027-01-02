# Adding a Homelab Node

Install or reinstall a homelab node with `reimage`, the dev-shell wrapper
around [nixos-anywhere](https://github.com/nix-community/nixos-anywhere). The
disk layout comes from `modules/nixos/homelab/disko.nix`, so there's no manual
partitioning. Before adding a second node, read
[Second node](homelab.md#second-node).

## 1. Add the host to the flake

Do this before imaging.

1. Create `hosts/homelab/<name>/default.nix`, modelled on
   `hosts/homelab/alpha/default.nix`:

   ```nix
   _: {
     imports = [
       ./hardware.nix
       # services from ../../../modules/nixos/homelab/services/, if any
     ];

     networking.hostName = "<name>";

     # /dev/nvme0n1 (NVMe), /dev/sda (SATA), /dev/vda (virtio VM).
     # With other drives attached, use /dev/disk/by-id/...: this disk is wiped.
     disko.devices.disk.main.device = "/dev/nvme0n1";

     system.stateVersion = "26.05"; # the release at install time; never change it
   }
   ```

   `mkHomelabHost` already provides core (docker, sops, tailscale, SSH), disko,
   root SSH for deploy-rs and the password files written by `reimage`. Core also
   mounts `/mnt/zach_nas` on every host.

2. Create a placeholder `hosts/homelab/<name>/hardware.nix` containing `_: { }`.
   `reimage` overwrites it with the generated config, but the flake has to
   evaluate before that.

3. Add the node to `homelabHosts` in `flake.nix`:

   ```nix
   homelabHosts = {
     alpha = { };
     <name> = { };
   };
   ```

   That creates `nixosConfigurations.<name>` and `deploy.nodes.<name>` (reached
   as `root@<name>`).

4. Add an SSH alias for it in `modules/home/ssh.nix`, next to `alpha`, and
   rebuild your workstation. There's no `Host *` match for tailnet machines, so
   without this `ssh <name>` and `deploy` won't use `~/.ssh/tailscale_ed25519`:

   ```nix
   "<name>" = {
     HostName = "<name>";
     User = "trace";
     IdentityFile = "~/.ssh/tailscale_ed25519";
   };
   ```

5. `git add` the new files. Flakes only see tracked files, so an untracked
   `hosts/homelab/<name>/` doesn't exist as far as `reimage` is concerned.

No secrets setup is needed: nodes share the homelab age key
([Keys](secrets.md#keys)).

## 2. Boot the target into the NixOS installer

1. Download the **minimal** ISO from <https://nixos.org/download/#nixos-iso>
   and write it to a USB stick (`sudo dd if=nixos-minimal-*.iso of=/dev/sdX
   bs=4M status=progress conv=fsync`), or attach it to the VM.
2. Boot from it in UEFI mode. It drops to a shell as `nixos`.
3. Let nixos-anywhere in as root, and note the IP:

   ```bash
   sudo passwd root
   ip addr
   ```

   For a static address: `ip addr add <ip>/24 dev <iface>`, `ip route add
   default via <gateway>`, and a `nameserver` line in `/etc/resolv.conf`.

## 3. Run `reimage`

From the repo root on a workstation:

```bash
nix develop        # or let direnv load it
reimage <name> <installer-ip>
```

It needs the homelab age key at `~/.config/sops/age/homelab.txt` (restore it
from 1Password if it's missing). It prompts for the **LUKS passphrase** and the
**account password** (for `root` and `trace`), then:

- stages the password hash (`/etc/initial-password-hash`), the homelab age key
  and the node's SSH host key (from `<name>_ssh_host_ed25519_key` in
  `secrets/homelab.yaml`) onto the node; nothing typed goes into git;
- runs nixos-anywhere, which writes `hosts/homelab/<name>/hardware.nix`,
  partitions and encrypts the disk, installs `.#<name>` and reboots.

The details are in the `reimage` script in `flake.nix`. Two things to know:
the password file only applies when an account is created (`passwd` changes
stick), and a node with no stored host key gets a new one, which `reimage`
adds to `secrets/homelab.yaml` and prints for pinning.

## 4. First boot

Enter the LUKS passphrase at the console. There's no remote unlock, so every
reboot needs one (a network KVM, or the VM's display). It boots
straight into the full config: it joins the tailnet with the auth key from
`secrets/common.yaml` as `<name>`, and starts SSH (tailnet only), Docker and
the services.

Commit the generated `hardware.nix`. On a new beta, set up its data drives next
([First drive](beta.md#first-drive)).

## 5. Verify

From a workstation:

```bash
tailscale status | grep <name>        # joined, under the right name
ssh <name> true                       # alias and key work
deploy .#<name>                       # deploy-rs reaches root@<name>
```

On the node (`ssh <name>`, then `sudo -i`):

```bash
systemctl --failed                    # nothing failed
ls /run/secrets                       # tailscale_auth_key, expressvpn_credentials, zach_nas_*, homelab secrets
ls /run/secrets | grep -E 'github|tailscale_ssh'   # no output: no workstation secrets
docker ps                             # containers up (if it runs services)
```

On a first install, setup units can time out while images download. Restart
whatever `systemctl --failed` lists.

Why there are no workstation secrets: see
[The files and who can read them](secrets.md#the-files-and-who-can-read-them).

## After a reimage

Run through this whenever a node is reinstalled, alpha included:

- **Tailscale name.** Remove the old machine in the
  [admin console](https://login.tailscale.com/admin/machines); otherwise the
  new one joins as `<name>-1`. Rename it back if that already happened.
- **SSH host key.** Nothing to do: `reimage` restores the stored one. If it
  printed "New SSH host key" (a node with no stored key), commit
  `secrets/homelab.yaml` and pin the printed key where workstations need it
  (for alpha, `modules/nixos/workstation/default.nix`), then rebuild
  the workstations.
- **hardware.nix.** Commit the regenerated file.
- **Service data.** The disk was wiped, and with it everything under `/srv`.
  [Restore it from beta](backups.md#restoring), or redo [alpha first-run setup](alpha-setup.md).
  beta's array isn't touched and mounts again by itself
  ([Storage](beta.md#storage)). On bare metal, still switch the enclosure off
  while reimaging.
- **Tailscale key expiry.** Disable it again for the new machine.

## Day-to-day

Deploy changes with `deploy .#<name>` (see [Dev shell](repo.md#dev-shell)).
