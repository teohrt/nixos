# Adding a Homelab Node

Step-by-step guide for provisioning a homelab node with nixos-anywhere. Disk layout (LUKS + LVM + swap) is handled declaratively by disko — no manual partitioning required. The node runs LXQt as a lightweight desktop with auto-login — accessible through the network KVM, while day-to-day management happens over SSH.

## Prerequisites

- Mini PC with network KVM attached (or a VM)
- USB flash drive (1 GB+) with the NixOS minimal ISO
- This flake repo cloned on your workstation
- The host already added to the flake (see step 1)

## 1. Add the Host to the Flake

Do this **before** imaging. Follow the [adding a host](adding-a-host.md) guide to:

1. Create `hosts/homelab/<hostname>/` with `default.nix` and `hardware.nix`
2. Register the host in `flake.nix` with `mkHomelabHost`
3. Set up secrets (SSH keys, etc. — the LUKS passphrase is typed interactively, not stored)

`mkHomelabHost` provides core NixOS, docker, sops, tailscale, and disko (no home-manager — server config is system-level only).

### Disk configuration

The disko module is included automatically by `mkHomelabHost`. Each host sets its disk device in [`default.nix`](../hosts/homelab/alpha/default.nix) — use `/dev/vda` for virtio VMs, `/dev/nvme0n1` for NVMe, or `/dev/sda` for SATA:

```nix
disko.devices.disk.main.device = "/dev/vda";
```

### Hardware config

For the initial provision, `hardware.nix` can be a placeholder — nixos-anywhere will generate the real one. After the first boot, copy the generated hardware config from the node:

```bash
ssh trace@<hostname> -- cat /etc/nixos/hardware-configuration.nix
```

Paste the output into `hosts/homelab/<hostname>/hardware.nix`.

## 2. Flash the Minimal ISO

Download the latest **NixOS minimal ISO** (not the graphical one):

```
https://nixos.org/download/#nixos-iso → Minimal ISO Image (64-bit Intel/AMD)
```

Flash it to USB:

```bash
# Find the USB device
lsblk

# Flash (replace /dev/sdX with your USB device)
sudo dd if=nixos-minimal-*.iso of=/dev/sdX bs=4M status=progress conv=fsync
```

## 3. Boot from USB via Network KVM

1. Plug the USB into the mini PC (or attach the ISO to the VM's CD-ROM)
2. Connect to the network KVM from your browser
3. Power on the mini PC and enter the BIOS (usually `F2` or `Del`)
4. Set USB as the first boot device — **make sure UEFI boot is enabled**
5. Save and exit — the NixOS installer will boot to a shell as the `nixos` user

## 4. Prepare the Target for nixos-anywhere

From the KVM console:

```bash
# The ISO boots as the nixos user — set a root password so nixos-anywhere can SSH in
sudo passwd root

# Confirm network connectivity and note the IP
ip addr
ping nixos.org
```

If you need to set a static IP:

```bash
ip addr add 192.168.1.X/24 dev eth0
ip route add default via 192.168.1.1
echo "nameserver 1.1.1.1" > /etc/resolv.conf
```

## 5. Run nixos-anywhere from Your Workstation

```bash
read -s "PASSPHRASE?Passphrase (LUKS + user accounts): " && echo
EXTRA=$(mktemp -d)
mkdir -p "$EXTRA/etc"
mkpasswd -m sha-512 "$PASSPHRASE" | tr -d '\n' > "$EXTRA/etc/initial-password-hash"
install -d -m700 "$EXTRA/home/trace/.config/sops/age"
cp ~/.config/sops/age/keys.txt "$EXTRA/home/trace/.config/sops/age/keys.txt"
chmod 600 "$EXTRA/home/trace/.config/sops/age/keys.txt"
nixos-anywhere \
  --disk-encryption-keys /tmp/luks.key <(echo -n "$PASSPHRASE") \
  --extra-files "$EXTRA" \
  --flake .#<hostname> \
  root@<mini-pc-ip>
rm -rf "$EXTRA"
unset PASSPHRASE
```

The passphrase is typed interactively and used for both LUKS encryption and the initial user/root passwords. The workstation's age key is copied so sops can decrypt secrets on first boot. Nothing is stored in version control.

nixos-anywhere will:
1. kexec into a NixOS installer environment
2. Partition and encrypt the disk via disko (ESP + LUKS + LVM with swap and root)
3. Install the full flake configuration
4. Reboot

After reboot, the node will prompt for the LUKS passphrase via the KVM console. Enter it and the system boots with the full flake config — tailscale, sops, docker, SSH, everything. No bootstrap config, no second rebuild needed.

## 6. Post-Provision Setup

After the first boot, grab the generated hardware config and commit it:

```bash
ssh trace@<hostname> -- cat /etc/nixos/hardware-configuration.nix
# Paste into hosts/homelab/<hostname>/hardware.nix, commit, and push
```

## 7. Verify

```bash
# Tailscale is connected
tailscale status

# SSH works over tailnet from your workstation
ssh <hostname>

# Secrets are decrypted
ls -la ~/.ssh/personal_github_ed25519

# Docker is running
docker ps
```

## Day-to-Day Management

Remote deploys use deploy-rs over Tailscale, SSHing as root with key auth:

```bash
deploy .#<hostname>
```

deploy-rs builds the config locally, copies the closure to the node, activates it, and automatically rolls back if the connection is lost after activation (magic rollback).

Each homelab host needs root SSH access configured in its `default.nix`:

```nix
users.users.root.openssh.authorizedKeys.keys =
  config.users.users.${username}.openssh.authorizedKeys.keys;
services.openssh.settings.PermitRootLogin = lib.mkForce "prohibit-password";
```

And a deploy node entry in `flake.nix`:

```nix
deploy.nodes.<hostname> = {
  hostname = "<hostname>";
  sshUser = "root";
  profiles.system = {
    user = "root";
    path = deploy-rs.lib.${system}.activate.nixos inputs.self.nixosConfigurations.<hostname>;
  };
};
```

The network KVM remains available as a fallback if SSH and Tailscale are both down, and for entering the LUKS passphrase after a reboot.

## 8. Wire Up Services

After first boot, the NixOS config creates all containers and directories, but the services themselves need initial configuration through their web UIs. Work through these in order — later services depend on earlier ones being configured first.

**Important:** the arr containers and Seerr run in their own network namespaces with `--add-host=alpha:host-gateway`. When configuring one service to reach another, use `alpha` as the hostname — `localhost` inside a container is the container itself, not the host.

### Wave 1: Independent services

These can be set up in any order, no dependencies on each other.

**Authentik** (`http://alpha:9090`):
- Sign in as `akadmin` with the sops secret `authentik_bootstrap_password`
  (Authentik sets it on first start). Do this first: every app marked
  "behind Authentik" below sends you here to log in

**Portainer** (`http://alpha:9443`, behind Authentik):
- Nothing to do: the admin account and Authentik login are set up from sops (see [Portainer OAuth](homelab.md#portainer-oauth)). Click "Login with OAuth"
- You can check any container's logs from its web UI instead of SSH (`Containers > select container > Logs`)

**File Browser** (`http://alpha:8082`, behind Authentik):
- Nothing to do: Authentik logs you in, and your Authentik user becomes a File Browser admin on first visit

**Jellyfin** (`http://alpha:8096`):
- Run the initial setup wizard
- Create admin user
- Add movie library → content folder `/media/movies`
- Add TV library → content folder `/media/tv`

**Immich** (`http://alpha:2283`):
- Create admin account via the onboarding flow

**qBittorrent** (`http://alpha:8080`, behind Authentik):
- No login of its own: browsing to `alpha:8080` goes through Authentik (see [homelab.md](homelab.md#logins-authentik-only))
- Settings > Downloads > Default Torrent Management Mode: **Automatic** (critical — Manual mode ignores category save paths)
- Default save path: `/data/torrents`
- Create category `radarr` with save path `/data/torrents/movies`
- Create category `tv-sonarr` with save path `/data/torrents/tv`

### Wave 2: Radarr + Sonarr

Set these up before Prowlarr so their API keys are available.

**Radarr** (`http://alpha:7878`, behind Authentik):
- Settings > Media Management > Add root folder: `/data/media/movies`
- Settings > Download Clients > Add qBittorrent:
  - Host: `alpha`, Port: `8080`
  - Leave API Key, Username and Password empty
  - Category: `radarr`
- Note the API key (Settings > General) — Prowlarr and Seerr need it

**Sonarr** (`http://alpha:8989`, behind Authentik):
- Settings > Media Management > Add root folder: `/data/media/tv`
- Settings > Download Clients > Add qBittorrent:
  - Host: `alpha`, Port: `8080`
  - Leave API Key, Username and Password empty
  - Category: `tv-sonarr`
- Note the API key (Settings > General) — Prowlarr and Seerr need it

### Wave 3: Services that need Radarr/Sonarr API keys

**Prowlarr** (`http://alpha:9696`, behind Authentik):
- Add torrent indexers
- Settings > Apps > Add Sonarr: `alpha:8989` + Sonarr API key
- Settings > Apps > Add Radarr: `alpha:7878` + Radarr API key
- Prowlarr pushes indexers to both automatically

**Seerr** (`http://alpha:5055`):
- Run the setup wizard
- Add Radarr server: host `alpha`, port `7878`, root folder `/data/media/movies`, set as default
- Add Sonarr server: host `alpha`, port `8989`, root folder `/data/media/tv`, set as default

### No setup needed

These services are fully declarative — no manual wiring after deploy:
- **Homepage** — config generated by Nix
- **Gluetun** — VPN credentials from sops
- **FlareSolverr** — stateless
- **Authentik's apps** — the providers, applications and access group come
  from the blueprint in `authentik.nix`

## Re-imaging a Node

To wipe and re-provision an existing node, boot it from the ISO again and repeat from step 4. nixos-anywhere handles everything — no need to manually partition or write a bootstrap config.
