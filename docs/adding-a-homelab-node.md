# Adding a Homelab Node

How to install (or reinstall) a homelab node with `reimage`, the dev-shell
wrapper around [nixos-anywhere](https://github.com/nix-community/nixos-anywhere).
Nodes are headless: no desktop, managed over SSH on the tailnet. The disk layout
(GPT, ESP, LUKS, LVM with swap and root) comes from
`modules/nixos/homelab/disko.nix`, so there's no manual partitioning.

> **Second node?** The service modules in `modules/nixos/homelab/services/`
> still assume they run on `alpha`: `authentik.nix` hardcodes alpha's name and
> tailnet IP, and Homepage, Portainer and xyOps link to `http://alpha:<port>`.
> A new node can run its own services, or none, but it can't import those
> modules unchanged.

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

     # /dev/nvme0n1 (NVMe), /dev/sda (SATA), /dev/vda (virtio VM)
     disko.devices.disk.main.device = "/dev/nvme0n1";

     system.stateVersion = "26.05"; # the release at install time; never change it
   }
   ```

   `mkHomelabHost` already provides core (docker, sops, tailscale, SSH), disko,
   root SSH for deploy-rs and the password files written by `reimage`. Add
   `../../../modules/nixos/optional/zach-nas.nix` if the node needs
   `/mnt/zach_nas`.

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

No secrets setup is needed: the node uses the shared homelab age key (see
[secrets.md](secrets.md)).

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
from 1Password if it's missing). It then:

1. prompts for the **LUKS passphrase** and, separately, the **account
   password** (used for both `root` and `trace`);
2. stages, in a private temp dir that's removed on exit:
   - `/etc/initial-password-hash`: a SHA-512 crypt of the account password,
     mode 600, read by `hashedPasswordFile`. `users.mutableUsers` is on, so
     it only sets the password when the account is created; a later
     `passwd` change sticks and editing the file does nothing;
   - `/var/lib/sops-nix/key.txt`: a copy of the homelab age key, mode 600;
   - `/etc/ssh/ssh_host_ed25519_key`: the node's SSH host key, decrypted
     from `<name>_ssh_host_ed25519_key` in `secrets/homelab.yaml`. A node
     without one gets a new key, which `reimage` stores there (commit
     `secrets/homelab.yaml` afterwards) and prints the public half of, for
     pinning;
3. runs nixos-anywhere with `--generate-hardware-config`, which writes
   `hosts/homelab/<name>/hardware.nix` from the target, partitions and
   encrypts the disk with disko, installs the flake's `.#<name>`, and reboots;
4. runs `nixfmt` on `hardware.nix` so `nix flake check` (and `deploy`) passes.
   statix skips `hardware.nix`, since it's generated.

The staged files persist on the node. Nothing typed goes into git. Because
the host key is restored, a reinstalled node keeps its SSH identity:
workstations' `known_hosts` and pins stay valid.

## 4. First boot

Enter the LUKS passphrase at the console (the node has no remote unlock, so
every reboot needs the console: a network KVM, or the VM's display). It boots
straight into the full config: it joins the tailnet with the auth key from
`secrets/common.yaml` as `<name>`, and starts SSH (tailnet only), Docker and
the services.

Commit the generated `hardware.nix`.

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

There are no GitHub keys and no tailnet SSH key on a homelab node: it can't
decrypt `secrets/workstation.yaml`, deliberately, so a compromised node can't
SSH into the workstations.

## After a reimage

Run through this whenever a node is reinstalled, alpha included:

- **Tailscale name.** Remove the old machine in the
  [admin console](https://login.tailscale.com/admin/machines); otherwise the
  new one joins as `<name>-1`. Rename it back if that already happened.
- **SSH host key.** Nothing to do: `reimage` restores the stored one. If it
  printed "New SSH host key" (a node with no stored key), commit
  `secrets/homelab.yaml` and pin the printed key where workstations need it
  (for alpha, `modules/nixos/workstation/mount-alpha-data.nix`), then rebuild
  the workstations.
- **hardware.nix.** Commit the regenerated file.
- **Service data.** The disk was wiped, and with it everything under `/srv`.
  Restore it from wherever you keep backups, or redo the in-app setup below.

## Wire up services (alpha)

The Nix config creates the containers, directories and Authentik's apps, but
some apps need setup in their own UIs on a fresh `/srv`. Work through the
waves in order.

Inside a container, `localhost` is the container itself, and the apps' host
ports are on `127.0.0.1`, which containers can't reach. The arr apps share the
`arr` docker network and reach each other by container name: `qbittorrent`,
`sonarr`, `radarr`, `prowlarr`, `flaresolverr`. Browsers always use
`http://alpha:<port>`. The one exception is Seerr reaching Jellyfin: Jellyfin
isn't on the `arr` network, so Seerr uses `alpha` (mapped to the docker
bridge with `--add-host`), port `18096`.

### Wave 1: independent services

**Authentik** (`http://alpha:9090`):
- Sign in as `akadmin` with the sops secret `authentik_bootstrap_password`
  (Authentik sets it on first start). Do this first: every app marked
  "behind Authentik" sends you here to log in.

**Portainer** (`http://alpha:9443`, behind Authentik; plain HTTP despite the
port number, see [Portainer OAuth](homelab.md#portainer-oauth)):
- Nothing to do: the admin account and the OAuth login come from sops. Click
  "Login with OAuth".

**File Browser** (`http://alpha:8082`, behind Authentik):
- Nothing to do: your Authentik user becomes a File Browser admin on first
  visit.

**Jellyfin** (`http://alpha:8096`):
- Run the setup wizard and create the admin user.
- Add a movie library at `/media/movies` and a TV library at `/media/tv`.

**Immich** (`http://alpha:2283`):
- Create the admin account in the onboarding flow.

**RomM** (`http://alpha:8085`):
- The first visit creates the admin account.

**qBittorrent** (`http://alpha:8080`, behind Authentik):
- No login for you or the arr apps: qBittorrent whitelists the `arr`
  network, which nginx connects from (see [Logins](homelab.md#logins)).
- Tools > Options > WebUI > Authentication: still set a username and
  password; anything outside the `arr` network would need them.
- Settings > Downloads > Default Torrent Management Mode: **Automatic**
  (Manual mode ignores category save paths).
- Default save path: `/data/torrents`.
- Category `radarr` with save path `/data/torrents/movies`.
- Category `tv-sonarr` with save path `/data/torrents/tv`.

### Wave 2: Radarr and Sonarr

Set these up before Prowlarr so their API keys exist.

Radarr, Sonarr and Prowlarr skip their own login for nginx, so you only see
Authentik's. They still want a Forms user as a backstop: set one when they
ask, or with the API key from `config.xml` (Radarr shown; Sonarr is port 8989
and `api/v3`, Prowlarr 9696 and `api/v1`):

```bash
ssh root@alpha
K=$(grep -oP '(?<=<ApiKey>)[^<]+' /srv/radarr/config.xml)
curl -s -H "X-Api-Key: $K" http://127.0.0.1:7878/api/v3/config/host \
  | jq '.username = "me" | .password = "PASSWORD" | .passwordConfirmation = "PASSWORD"' \
  | curl -s -o /dev/null -w '%{http_code}\n' -X PUT -H "X-Api-Key: $K" \
      -H 'Content-Type: application/json' -d @- http://127.0.0.1:7878/api/v3/config/host
```

**Radarr** (`http://alpha:7878`, behind Authentik):
- Settings > Media Management > root folder `/data/media/movies` (not
  `/data/torrents/movies`, or nothing gets hardlinked into the library).
- Settings > Download Clients > qBittorrent: host `qbittorrent`, port `8080`,
  no username or password, category `radarr`.
- Note the API key (Settings > General) for Prowlarr and Seerr.

**Sonarr** (`http://alpha:8989`, behind Authentik):
- Settings > Media Management > root folder `/data/media/tv`.
- Settings > Download Clients > qBittorrent: host `qbittorrent`, port `8080`,
  no username or password, category `tv-sonarr`.
- Note the API key.

### Wave 3: services that need the API keys

**Prowlarr** (`http://alpha:9696`, behind Authentik):
- Add torrent indexers.
- Settings > Apps > Sonarr: Prowlarr server `http://prowlarr:9696`, Sonarr
  server `http://sonarr:8989`, Sonarr's API key. Same for Radarr
  (`http://radarr:7878`). Prowlarr then pushes indexers to both.
- Settings > Indexers > FlareSolverr proxy, if an indexer needs it: host
  `http://flaresolverr:8191/`.
- If you add qBittorrent as a download client here too: host `qbittorrent`,
  port `8080`, no username or password.

**Seerr** (`http://alpha:5055`):
- Setup wizard: Jellyfin at host `alpha`, port `18096` (the docker bridge
  port, not nginx's).
- Radarr server: host `radarr`, port `7878`, root folder `/data/media/movies`,
  set as default.
- Sonarr server: host `sonarr`, port `8989`, root folder `/data/media/tv`,
  set as default.

### No setup needed

- **Homepage**: config generated by Nix.
- **Gluetun**: VPN credentials from sops.
- **FlareSolverr**: stateless.
- **xyOps**: login comes from Authentik; the Mirror plugin and declared jobs
  are pushed by `xyops-sync`.
- **Authentik's apps**: providers, applications and the access group come
  from the blueprint in `authentik.nix`.

## Day-to-day

`deploy .#<name>` from the dev shell builds locally, copies the closure as
`root@<name>` over the tailnet, activates it, and rolls back if the SSH
connection is lost after activation. Keep console access (KVM or VM display)
as the fallback when Tailscale or SSH is down, and for the LUKS passphrase
after every reboot.
