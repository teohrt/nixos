# The Homelab

How `alpha` works: what runs, what's reachable from where, who is trusted, and
where data lives. The NAS, `beta`, has [its own page](beta.md). Installing
either is in [Adding a homelab node](adding-a-homelab-node.md); setting up alpha's apps in
[alpha first-run setup](alpha-setup.md); the reasons behind the design in
[Decisions](decisions.md).

## What alpha is

`alpha` is built by `mkHomelabHost` from `hosts/homelab/alpha/default.nix`,
which imports one module per service from `modules/nixos/homelab/services/`.
The homelab role (`modules/nixos/homelab/`) adds the disko layout, root SSH
for deploy-rs, the files `reimage` writes and the `homelab.*` options.
It's headless and managed over SSH on the tailnet.

alpha is a libvirt VM today and is moving to bare metal; see
[VM assumptions](#vm-assumptions).

### Second node

The service modules assume they run on `alpha`: Authentik's `publicHost`,
and the `http://alpha:<port>` links in Homepage, Portainer and xyOps. A new
node can run its own services, or none, but can't import those modules
unchanged. [`beta`](beta.md) imports none of them.

## Architecture

```
Tailscale clients
      |
      v
  nginx on alpha, admitted on tailscale0 only
      |
      |  Open: no login, or the app's own
      +-- Homepage (:3000)            -- no login
      +-- Jellyfin (:8096)            -- reads /srv/data/media
      +-- Immich (:2283)
      +-- RomM (:8085)                -- reads /srv/data/roms
      +-- Seerr (:5055)
      |
      |  Behind Authentik: nginx checks every request first
      +-- Authentik (login :9090; server, worker, Postgres)
            |
            +-- Sonarr (:8989)
            +-- Radarr (:7878)
            +-- Prowlarr (:9696)
            +-- File Browser (:8082)
            +-- Portainer (:9443)     -- also signs in to Authentik over OAuth
            +-- xyOps (:5522)         -- scheduled file mirrors (rclone)
            +-- qBittorrent (:8080)
                  |
                  +-- runs inside Gluetun (ExpressVPN), the VPN gateway container
```

Browsers use `http://alpha:<port>`. nginx listens on that port and proxies to
the app on host loopback at the port plus 10000 (`homelab.backendPort`).
Only qBittorrent's traffic goes through the VPN.

Every service is a container from `virtualisation.oci-containers`, pinned by
tag and digest; nginx is the native `services.nginx`, configured in
`authentik.nix`. Each service module has the same shape: containers, host
directories under `/srv/<service>` via tmpfiles, an `init-<name>-network`
oneshot for its own docker network, and ports published on `127.0.0.1`.

## Exposure

| Address | What | Who can reach it |
|---------|------|------------------|
| all interfaces, firewalled to `tailscale0` | nginx: every port in the diagram | the tailnet |
| tailnet (`tailscale0` is trusted) | SSH :22, key-only; `root` with a key (deploy-rs, SSHFS) | the tailnet |
| all interfaces | Tailscale's UDP port | anyone (WireGuard) |
| `127.0.0.1` | every app, on its port plus 10000; Authentik's server :9000 | processes on alpha; not containers |
| docker bridge `172.17.0.1` | Jellyfin :18096 (nginx, Seerr), Gluetun control :8000 (Homepage; only `GET /v1/publicip/ip`), nginx's Authentik vhost :9090 (Portainer OAuth) | containers and alpha |
| nothing | FlareSolverr, databases, Redis/Valkey, Immich ML, the socket proxy | their own docker network |

Nothing is published on `0.0.0.0` or forwarded from the internet. The publish
address is what restricts a container, not the NixOS firewall
([why](decisions.md#publish-addresses-not-the-firewall)).

Each service gets its own docker network and reaches its parts by container
name. Two exceptions: the arr apps share the `arr` network (one trust zone,
[why](decisions.md#the-arr-stack-is-one-trust-zone)), and Jellyfin and
Portainer sit on the default bridge.

## Trust and logins

nginx asks Authentik's embedded outpost about every request to the apps
listed in `services` in `authentik.nix`; only the `authentik Admins` group
gets in. The outpost lookup pins `Host` and `X-Original-URL` to the vhost, so
a session for one app can't be replayed on another's port. The blueprint in
`authentik.nix` creates a proxy provider and application per app.

Behind that, each app accepts nginx's requests without a second login:

| App | How it trusts nginx |
|-----|---------------------|
| Sonarr, Radarr, Prowlarr | Forms login skipped for local addresses (`DisabledForLocalAddresses`), i.e. nginx and the `arr` network. Requires `ALLOWEDHOSTS` (`alpha` and the container name), and nginx must not send `X-Forwarded-For`. API keys work regardless. |
| qBittorrent | Login bypass for the `arr` subnet (`172.30.1.0/24`), reapplied by `arr.nix` on every start. nginx's loopback connections arrive from the `arr` gateway. |
| xyOps | Authentik user headers, accepted only from its network gateway `172.30.2.1`; admins get admin. `xyops-sync` logs in the same way as a `nix-sync` user. |
| File Browser | Authentik user headers from anyone who can connect; every user is admin. Alone on its network, loopback-only. |
| Portainer | OAuth against Authentik; see [Portainer](#portainer). |

Jellyfin, Immich, RomM and Seerr are in `openServices`: tailnet-only with
their own login. Homepage has no login at all.

To put another app behind Authentik, publish it on
`127.0.0.1:${toString (config.homelab.backendPort <port>)}` (not its own port,
which nginx takes) and add a line to `services` in `authentik.nix`, e.g.
`bazarr = app "Bazarr" 6767;` (the name is the Authentik slug and icon). An
app that keeps its own login goes in `openServices` instead. Add it to
Homepage's `services.yaml` too.

### Portainer

Portainer CE can't log in from a proxy header, so `authentik.nix` creates an
OAuth provider for it and the `portainer-settings` unit (`portainer.nix`)
configures Portainer through its API on every start: OAuth with SSO, the
client secret and the admin users. The local `admin` (sops
`portainer_admin_password`) still works if Authentik is down. Port 9443 is
plain HTTP: over HTTPS Portainer marks its cookie `Secure`, which the browser
drops on the `http://` ingress.

### Residual risks

- **Loopback is admin.** Any process on alpha can use xyOps, File Browser and
  qBittorrent as admin by sending nginx's requests. xyOps and File Browser are
  root-equivalent in practice. Containers can't reach loopback.
- **The tailnet is the perimeter.** Every tailnet device reaches every nginx
  port and SSH. Any ACLs live in the Tailscale admin console, not the repo.
- **Plain HTTP**, fine inside WireGuard
  ([why](decisions.md#tailnet-only-plain-http)).
- **Homepage's socket proxy** allows container inspect, which shows every
  container's environment, env-file secrets included.
- **The docker socket** is mounted into Portainer and the socket proxy;
  either compromised is root. Jellyfin shares the default bridge with
  Portainer and can reach its container port (it still needs a login).
- **The bridge from the LAN.** A LAN machine routing `172.17.0.0/16` via alpha
  reaches Jellyfin's login and Gluetun's public-IP endpoint, nothing else.
- **Credentials on disk**: the password hash and homelab age key, inside LUKS.

## Services

Only what isn't obvious from the module.

### The arr stack

`arr.nix`: Seerr takes requests, Prowlarr holds the indexers, Sonarr and
Radarr search and organise, qBittorrent downloads, FlareSolverr solves
CAPTCHAs for Prowlarr. They address each other by container name on `arr`;
Jellyfin isn't on it, so Seerr reaches it at `alpha:18096`
(`--add-host=alpha:host-gateway`).

**VPN.** qBittorrent shares [Gluetun](https://github.com/qdm12/gluetun)'s
network namespace, so Gluetun's kill switch applies to it unconditionally: if
the VPN drops, traffic stops. Gluetun therefore publishes qBittorrent's port.
There's no outbound carve-out; Gluetun always allows its own docker network,
which covers nginx and the arr apps. Gluetun's credentials are split out of
the shared `expressvpn_credentials` secret by `prepare-expressvpn-credentials`.

**Hardlinks.** qBittorrent, Sonarr and Radarr all mount `/srv/data` at
`/data`, so completed downloads are hardlinked into the library (instant, no
extra space; same filesystem only):

```
/srv/data/
├── torrents/          # qBittorrent downloads here
│   ├── movies/        # category "radarr"
│   └── tv/            # category "tv-sonarr"
├── media/             # Jellyfin reads from here (read-only)
│   ├── movies/        # Radarr's root folder
│   └── tv/            # Sonarr's root folder
└── roms/              # RomM
```

### xyOps

`xyops.nix` runs [xyOps](https://xyops.io/) as a scheduler for folder copies
with rclone. Jobs see `/srv/data` and `/mnt` at the same paths (`/mnt` is
`rslave`, so later mounts appear without a restart) and run as uid 1000.

- **Mirror plugin**: source, destination, mode (`sync` deletes extras, `copy`
  never deletes) and extra flags. Its script comes from the host's
  `/nix/store`, mounted read-only.
- **Retries** (declared jobs only; UI jobs need them set by hand): one run
  at a time, up to 5 retries 5 minutes apart, catch-up for missed schedules.
  A rerun resumes, since rclone skips copied files.
- **Jobs** can be declared in `homelab.xyops.jobs` (options in `jobModule`;
  IDs prefixed `nix`, UI edits reverted) or made in the UI, which
  `xyops-sync` never touches.

### RomM

ROMs go in `/srv/data/roms/<platform>/` using RomM's
[folder names](https://docs.romm.app/latest/Getting-Started/Folder-Structure/);
upload with File Browser, then scan in RomM. Metadata comes from Hasheous (no
key needed). PSP games need HTTPS, so they won't run yet
([why](decisions.md#tailnet-only-plain-http)).

### Homepage

Config is generated in `homepage/default.nix`. For container stats it talks
to a `docker-socket-proxy` allowing only `GET /containers/*`, not the socket.

## Storage

- **alpha's disk** (`modules/nixos/homelab/disko.nix`): one LUKS-encrypted
  LVM root. App state is under `/srv/<service>`. A reimage wipes it;
  it's [backed up to beta](backups.md) every night.
- **`/mnt/zach_nas`** (`modules/nixos/core/zach-nas.nix`, all hosts):
  Zach's NAS over SMB, the destination for xyOps mirrors. `cache=none`,
  because the link drains only a few MB/s and buffered writes from a big copy
  would stall every writing process.
- **`/srv/data`** (`modules/nixos/homelab/mount-beta-data.nix`): beta's `media`
  folder, over NFS. On the laptops it's `/mnt/beta_data/media`.
- **`/mnt/beta_photos`** (same file): beta's `photos` folder, where Immich keeps
  everything but its thumbnails. Those are in `/srv/immich/thumbs`, for fast
  scrolling. xyOps jobs can write here too, since they see all of `/mnt`.

**The apps that use those two folders need beta.** They won't start until the
folder is really beta's, so nothing lands on alpha's disk, and they retry every
30 seconds. If beta goes away while they run, they wait and carry on when it's
back. alpha sends an [alert](beta.md#alerts) after a few minutes. Deploying to
alpha while beta is off fails and rolls back.

## VM assumptions

To change when moving to bare metal, then run `reimage` and the
[after-reimage checklist](adding-a-homelab-node.md#after-a-reimage):

- `disko.devices.disk.main.device` (`/dev/vda` today);
- `network:` in `widgetsYaml` in `homepage/default.nix` (`enp1s0` today);
- `hardware.nix` (QEMU guest profile; `reimage` regenerates it).
