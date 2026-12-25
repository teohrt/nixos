# The Homelab

A tour of `alpha`, the homelab server in this repo, and the services it runs:
how the pieces fit together, what's reachable from where, and where the data
lives. Installing or reinstalling a node, and the first-run setup of the apps,
are in [Adding a homelab node](adding-a-homelab-node.md).

## What alpha is

`alpha` is built by `mkHomelabHost` from `hosts/homelab/alpha/default.nix`,
which imports its workload from `modules/nixos/homelab/services/`: Jellyfin,
Immich, RomM, a Homepage dashboard, a VPN-gated download stack (the "arr"
apps), Portainer, File Browser, xyOps for scheduled file mirroring, and
Authentik as the single sign-on in front of the admin apps.

The homelab role (`modules/nixos/homelab/`) adds, on top of core: the disko
disk layout, root SSH for deploy-rs, the account password file and age key
path written by `reimage`, and the `homelab.dockerBridge` option. No
home-manager and no desktop: alpha is managed over SSH on the tailnet.

alpha is a libvirt VM today and is moving to bare metal on the home LAN. Its
services are tailnet-only by design, and stay that way on the LAN: devices
that want them (TVs included) need Tailscale. Things that change with the
move are listed under [Moving to bare metal](#moving-to-bare-metal).

## Architecture overview

```
Tailscale clients
      |
      v
  nginx on alpha, alpha's tailnet IP only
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

Browsers always use `http://alpha:<port>`. nginx listens on that port and
proxies to the app on host loopback, at the same port plus 10000. The open services
talk to the internet directly; only qBittorrent's traffic goes through the
VPN. FlareSolverr and Gluetun's control API aren't browser-facing.

## Exposure model

### What listens where

| Address | What | Who can reach it |
|---------|------|------------------|
| all interfaces, firewalled to `tailscale0` | nginx: every port in the diagram above | every device on the tailnet |
| tailnet (`tailscale0` is a trusted interface) | SSH on :22, key-only; `root` allowed with a key (deploy-rs, SSHFS) | every device on the tailnet |
| all interfaces | Tailscale's UDP port | anyone (WireGuard; that's how the tailnet works) |
| `127.0.0.1` | every app nginx serves, on its port plus 10000 (Radarr on :17878), plus Authentik's server on :9000 | processes on alpha only; containers can't reach host loopback |
| docker bridge `172.17.0.1` | Jellyfin :18096 (for nginx and Seerr), Gluetun's control server :8000 (for Homepage's widget; only `GET /v1/publicip/ip` is open), nginx's Authentik vhost :9090 (for Portainer's OAuth calls) | containers and alpha itself |
| nothing | FlareSolverr, the databases, Redis/Valkey, Immich machine learning, the docker socket proxy | their own docker network only |

No container is published on `0.0.0.0` and nothing is forwarded from the
internet.

The publish address is the control, not the NixOS firewall: Docker DNATs
published ports through FORWARD, so `networking.firewall.allowedTCPPorts`
never sees them, and a bare `"PORT:PORT"` publish is open on every interface,
LAN included. That's why there are no `allowedTCPPorts` entries for the
services. The only firewall rule they add is `docker0` :9090, for Portainer.

nginx is different: it's a host process, so the NixOS firewall does apply to
it. It listens on `0.0.0.0`, and the firewall admits it only on `tailscale0`
(a trusted interface, `modules/nixos/core/tailscale.nix`). That needs no
tailnet IP in the config, so a reimage or a new IP doesn't affect it. The apps
publish on their port plus 10000 (`homelab.backendPort` in
`modules/nixos/homelab/options.nix`), because Linux won't let nginx bind
`0.0.0.0:<port>` while Docker holds `127.0.0.1:<port>`.

### Docker networks

Containers that need each other share a network and use container names;
nothing else shares it.

| Network | Containers |
|---------|------------|
| `arr` (`172.30.1.0/24`) | Gluetun (qBittorrent shares its network stack, alias `qbittorrent`), Sonarr, Radarr, Prowlarr, Seerr, FlareSolverr |
| `xyops` (`172.30.2.0/24`) | xyOps, alone |
| `filebrowser` | File Browser, alone |
| `homepage` | Homepage and its docker socket proxy |
| `authentik` | Authentik server, worker, Postgres |
| `immich` | Immich server, machine learning, Valkey, Postgres |
| `romm` | RomM and MariaDB |
| default bridge | Jellyfin, Portainer |

`arr` is one trust zone: its containers skip each other's logins, on the
assumption that a compromise of one (qBittorrent talks to torrent peers,
FlareSolverr loads arbitrary pages) means the rest fall too. The boundary is
around the network: nothing else is attached, and its WebUIs publish only on
host loopback, behind Authentik. Every container on `arr` except Gluetun also
drops `NET_RAW`, which none of them needs.

### Who is trusted, and how

- **Authentik forward auth** (`services` in `authentik.nix`): nginx asks
  Authentik about every request to Sonarr, Radarr, Prowlarr, qBittorrent,
  File Browser, Portainer and xyOps. Only the `authentik Admins` group is let
  in. Details under [Logins](#logins).
- **Trusted by source address or header**, i.e. no login of their own for
  requests that come the way nginx's do:
  - xyOps trusts Authentik user headers from `172.30.2.1`, its network's
    gateway. Connections over host loopback arrive from there.
  - File Browser trusts Authentik user headers from anyone who can connect.
    It's alone on its network and published only on loopback.
  - qBittorrent skips its login for `172.30.1.0/24`, the whole `arr`
    network: the arr apps, and nginx, whose loopback connections arrive from
    the `arr` gateway.
  - Sonarr, Radarr and Prowlarr skip their Forms login for local addresses
    (`<APP>__AUTH__REQUIRED=DisabledForLocalAddresses`), which is the same
    set: nginx and the rest of `arr`. The Forms login remains for any other
    source. Their API keys work regardless; that's how they, Prowlarr and
    Seerr talk to each other.
  - That setting requires an Allowed Hosts list
    (`<APP>__SERVER__ALLOWEDHOSTS`): `alpha` and the app's container name.
    A request for any other Host (say the tailnet IP or a MagicDNS FQDN)
    gets a 400; add the name there if you browse to it that way.
  - nginx must not send them `X-Forwarded-For`: from an untrusted proxy
    (nothing is in their Trusted Networks) the header cancels the local
    bypass, and you'd get the Forms login again.
- **Own login only** (`openServices` in `authentik.nix`, no forward auth):
  Jellyfin, Immich, RomM, Seerr.
- **No login at all**: Homepage. Anyone on the tailnet sees the dashboard and
  container stats.

### Residual risks

- **Any process on alpha that can reach loopback** can use xyOps, File Browser
  and qBittorrent as admin, by sending the requests nginx sends. xyOps and
  File Browser admin are root-equivalent in practice (xyOps runs commands
  with `/srv/data` and `/mnt` mounted, File Browser can write all of `/srv`).
  Containers can't do this.
- **The tailnet is the perimeter.** Every tailnet device reaches every nginx
  port and SSH. The repo has no Tailscale ACLs; any restriction has to be set
  in the Tailscale admin console.
- **Plain HTTP.** Fine inside WireGuard, not off the tailnet; see
  [Before leaving Tailscale](#before-leaving-tailscale).
- **Homepage's socket proxy** allows container inspect, which shows every
  container's environment, including secrets loaded from env files
  (Authentik's, Immich's, RomM's). A compromised Homepage can read them.
- **The docker socket** is mounted into Portainer and the socket proxy;
  either one compromised is root on alpha. Portainer shares the default
  bridge with Jellyfin, so Jellyfin can reach Portainer's container port
  directly (it still needs a Portainer login).
- **The bridge publishes from the LAN.** A LAN machine that adds a route to
  `172.17.0.0/16` via alpha can reach Jellyfin's login page and Gluetun's
  public-IP endpoint. Nothing else.
- **Credentials on disk.** `/etc/initial-password-hash` (SHA-512 crypt of the
  root and `trace` password, mode 600) and the homelab age key stay on alpha,
  inside LUKS.
- **Reboots need the console** for the LUKS passphrase; there's no remote
  unlock.

## Container strategy

Every service runs as a Docker container through
`virtualisation.oci-containers` rather than native NixOS modules
(`services.jellyfin`, `services.immich`, ...). The upstream images are what
each project documents, they'd move to another host unchanged, and debugging
looks the same for every service (`docker logs`, `docker exec`). The tradeoff
is that NixOS manages the runtime and the container config, not the app.

The exception is nginx, the reverse proxy in front of everything
(`services.nginx`, configured in `authentik.nix`). It's infrastructure: its
config is checked at build time, changes apply with a reload, and NixOS's ACME
support can give it certificates later.

`modules/nixos/core/docker.nix` doesn't start the daemon at boot
(`enableOnBoot = false`); socket activation starts it on first use, which on
alpha is at boot anyway because every container unit depends on it.
`modules/nixos/homelab/options.nix` declares `homelab.dockerBridge`, the
host's address on `docker0` (`172.17.0.1`), and sets Docker's `bip` from it;
modules read the address from there.

Each service module follows the same shape: containers in
`virtualisation.oci-containers.containers`, host directories under
`/srv/<service>` via `systemd.tmpfiles.rules`, an `init-<name>-network`
oneshot if it has its own docker network (oci-containers can't create
networks), and ports published on `127.0.0.1` for nginx, or on the docker
bridge only where another container needs them. Images are pinned by tag and
digest.

## Jellyfin

`jellyfin.nix` runs a single `jellyfin/jellyfin` container. Its config and
transcoding cache live under `/srv/jellyfin`, and it mounts
`/srv/data/media/movies` and `/srv/data/media/tv` read-only: it only serves
media that something else has organized onto disk. It publishes `:18096` on the
docker bridge (nginx and Seerr reach it there); browsers use nginx on
`:8096`.

## Immich

`immich.nix` is four containers on an `immich` network: `immich-server` (API
and web UI, `127.0.0.1:2283`), `immich-machine-learning` (face and object
recognition), `immich-redis` (Valkey) and `immich-postgres` (a Postgres image
with the `vectorchord` extensions Immich needs). They address each other by
container name. Uploads land in `/srv/immich/upload`, Postgres data in
`/srv/immich/postgres`. The database password comes from sops through a
`sops.templates` env file. nginx allows large uploads with long timeouts.

## RomM

`romm.nix` runs [RomM](https://romm.app/), a retro game library: it scans a
ROM folder, pulls cover art and metadata, and plays games in the browser with
[EmulatorJS](https://emulatorjs.org/), saving saves and states on the server
so they follow you between devices. It's published on `127.0.0.1:8085` with
RomM's own login (the first visit creates the admin).

It's two containers on a `romm` network: `romm` (web UI, API and a bundled
Redis for its task queue) and `romm-db` (MariaDB). RomM exits if the database
isn't ready on first boot, and systemd restarts it until it connects. The
database passwords and `ROMM_AUTH_SECRET_KEY` are sops secrets, fed in through
templates.

ROMs go in `/srv/data/roms/<platform>/`, using RomM's
[platform folder names](https://docs.romm.app/latest/Getting-Started/Folder-Structure/)
(`gba`, `snes`, `n64`, `psx`, ...); upload them with File Browser, then run a
scan from RomM's UI. That folder is mounted at `/romm/library/roms`, inside
`/srv/romm/library`, so firmware RomM stores under `library/bios` stays out of
the ROM folder. State lives under `/srv/romm` (`assets` for saves and states,
`resources` for scraped art, `config`, `redis-data`, `db`).

Metadata comes from Hasheous, which needs no API key. IGDB, ScreenScraper,
RetroAchievements and SteamGridDB give better results but need accounts; their
keys would go in as more sops secrets.

PSP games need HTTPS (the `ppsspp` core uses `SharedArrayBuffer`, which
browsers only allow in secure contexts), so they won't run until alpha has the
domain and certificate described in
[Before leaving Tailscale](#before-leaving-tailscale).

## xyOps

`xyops.nix` runs [xyOps](https://xyops.io/), the successor to
[Cronicle](https://github.com/jhuckaby/Cronicle), as a scheduler for file
copies. Each job copies one folder to another with
[rclone](https://rclone.org/), on a schedule or by hand. The UI lists every
job and its next run, shows a live progress bar, speed and log, and keeps the
history of past runs. It's at `http://alpha:5522`, behind Authentik.

It's one container, the conductor (web UI, API, scheduler) with its worker
(xySat) inside the same container (`XYOPS_xysat_local`). Jobs run in the
container and see these host folders at the same paths:

- `/srv/data`
- `/mnt`, mounted `rslave` so shares mounted after the container starts
  (`/mnt/zach_nas`, see [Storage and mounts](#storage-and-mounts)) appear in it
  without a restart.

State lives under `/srv/xyops` (`data`, `conf`, `logs`).

### The Mirror plugin

Jobs use the "Mirror" plugin defined in `xyops.nix`, with four fields: source,
destination, mode, and extra rclone flags. Its command is a script from the
Nix store (`xyops-mirror`); the container mounts the host's `/nix/store`
read-only, so rclone doesn't need to be in the image. The script turns
rclone's stats into xyOps's progress bar and status line ("12 GiB of 40 GiB ·
45 MiB/s · 120/800 files"). It runs as uid 1000, gid 100, so copied files
match the rest of `/srv/data` and the SMB mount.

- **Mirror (`sync`)** makes the destination identical to the source,
  deleting files at the destination that aren't in the source.
- **Copy (`copy`)** only adds and updates files, never deletes.

### Interrupted jobs

rclone skips files already at the destination, so running a job again carries
on where the last run stopped (a partly copied file starts over). Every job
gets:

- one run at a time, with one more queued behind it;
- up to 5 retries, 5 minutes apart, after a failure (rclone errors, a run cut
  off by a restart, a worker that stopped reporting);
- for scheduled jobs, catch-up: a run missed while alpha or xyOps was down
  happens when it's back.

A run you abort by hand isn't retried.

### Jobs in git and jobs in the UI

Both kinds work at the same time:

- **Declared** in `homelab.xyops.jobs`, which would go in
  `hosts/homelab/alpha/default.nix` (none are declared today). `xyops-sync`
  pushes them into xyOps through its API whenever the container starts or the
  declared jobs change. Their IDs are the attribute name with a `nix` prefix.
  Edits made to them in the UI are reverted, and removing one from Nix deletes
  it from xyOps (unless it's running; then it's retried next time).
- **Made in the UI** (New Event, plugin "Mirror"). `xyops-sync` never touches
  these, since UI-made IDs never start with `nix`.

A declared job:

```nix
homelab.xyops.jobs.photos = {
  title = "Photos to Zach's NAS"; # default: the attribute name
  source = "/srv/data/photos";
  destination = "/mnt/zach_nas/photos";
  mode = "sync"; # or "copy"
  schedule = { hours = [ 3 ]; minutes = [ 0 ]; }; # daily at 03:00 UTC; null = by hand only
  flags = [ "--exclude" "*.tmp" ];
  enable = true;
};
```

`schedule` takes xyOps's fields (`years`, `months`, `days`, `weekdays`,
`hours`, `minutes`; leave one out to mean "every"). Times are UTC, like the
container's `TZ`. The option definitions are in `jobModule` in `xyops.nix`.

### Login, and how xyops-sync logs in

xyOps logs in whoever nginx says Authentik let in (`sso.json`, generated in
`xyops.nix`), creating the user on first visit; members of `authentik Admins`
get the admin privilege. It accepts those headers only from `172.30.2.1`, the
`xyops` network's gateway, checked against the connection's own address. The
only way to arrive from there is over host loopback, i.e. from a process on
alpha (see [Residual risks](#residual-risks)). xyOps's own `admin`/`admin`
account from first start can't be used while SSO is on; delete it under
**Users**.

`xyops-sync` gets its admin session the same way: it connects to
`127.0.0.1:5522` with Authentik-style headers naming a `nix-sync` user in
`authentik Admins`, so there's no API key to store. `nix-sync` shows up under
**Users** after the first run; each run logs out when done. Check it with
`journalctl -u xyops-sync`.

To update, change the pinned image tag and digest in `xyops.nix` after reading
the [release notes](https://github.com/pixlcore/xyops/releases).

## Homepage

`homepage/default.nix` runs the [Homepage](https://gethomepage.dev/)
dashboard on `127.0.0.1:3000`, served by nginx at `http://alpha:3000` with no
login. Its config (`services.yaml`, `widgets.yaml`, `settings.yaml`,
`bookmarks.yaml`) is generated with `pkgs.writeText` and mounted read-only, and
the background gif sits next to the module. `HOMEPAGE_ALLOWED_HOSTS` is pinned
to `alpha:3000`.

For live container status and stats, Homepage doesn't get the docker socket
(read-only mounting a socket doesn't limit API calls). It queries a
`tecnativa/docker-socket-proxy` on its own `homepage` network that allows only
`GET` requests to `/containers/*`; see [Residual risks](#residual-risks) for
what that still exposes. The Gluetun widget reads the VPN's public IP from
`alpha:8000`.

## The VPN and arr stack

`arr.nix` automates TV and movie downloads without letting torrent traffic
leave the box outside the VPN, even if the VPN drops.

### Gluetun as the gateway

[Gluetun](https://github.com/qdm12/gluetun) is a VPN gateway container with a
kill switch. It connects to ExpressVPN over OpenVPN, and its iptables rules
block all egress from its network namespace that isn't going through the
tunnel. If the VPN drops, traffic stops; there's no fallback to a direct
connection.

Only qBittorrent shares Gluetun's network namespace
(`--network=container:gluetun`): same IP, same interfaces, same rules, so the
kill switch applies to it unconditionally. That's also why Gluetun's container
publishes qBittorrent's port (`127.0.0.1:8080`): a container sharing another's
namespace can't publish its own.

There's no carve-out in the kill switch (`FIREWALL_OUTBOUND_SUBNETS` is
unset). Gluetun always allows its own docker network, which is all that's
needed: nginx connects over `127.0.0.1:8080` and arrives from the `arr`
gateway, and the arr apps connect from inside the network.

The other containers (Prowlarr, Sonarr, Radarr, Seerr, FlareSolverr) have
their own namespaces and are not behind the VPN. They search and manage; only
qBittorrent downloads.

### The services

- **Seerr**: the request frontend. Users browse and request movies and TV,
  and it forwards requests to Radarr and Sonarr.
- **Prowlarr**: the indexer manager. It holds the torrent indexers and pushes
  them to Sonarr and Radarr.
- **Sonarr** and **Radarr**: the automation for TV and movies. They search
  indexers (via Prowlarr), send grabs to qBittorrent, and organize the result
  into the library.
- **FlareSolverr**: solves CAPTCHAs for indexers that need it. Not published;
  Prowlarr reaches it at `http://flaresolverr:8191`.
- **qBittorrent**: the torrent client, downloading into `/srv/data/torrents`.

They all share the `arr` network and address each other by container name:
`qbittorrent:8080` (a network alias on Gluetun), `prowlarr:9696`,
`sonarr:8989`, `radarr:7878`, `flaresolverr:8191`. The one thing outside it is
Jellyfin, which Seerr reaches at `alpha:18096` (`--add-host=alpha:host-gateway`,
the docker bridge). The in-app settings that wire this up are in
[Wire up services](adding-a-homelab-node.md#wire-up-services-alpha).

### Media layout and hardlinks

qBittorrent, Sonarr and Radarr all mount `/srv/data` at `/data` (Jellyfin
mounts just the two media folders, read-only). Sonarr and Radarr hardlink
completed downloads into the library instead of copying, which is instant and
takes no extra space but only works within one filesystem, so every container
gets the same `/srv/data` mount.

```
/srv/data/
├── torrents/          # qBittorrent downloads here
│   ├── movies/        # qBittorrent category "radarr"
│   └── tv/            # qBittorrent category "tv-sonarr"
├── media/             # Jellyfin reads from here
│   ├── movies/        # Radarr hardlinks completed movies here
│   └── tv/            # Sonarr hardlinks completed TV here
└── roms/              # RomM
```

1. Prowlarr pushes indexers to Sonarr and Radarr.
2. Sonarr and Radarr search for wanted content and send grabs to qBittorrent.
3. qBittorrent downloads into `/data/torrents/movies` or `/data/torrents/tv`
   (by category), through the VPN.
4. When a download completes, Sonarr or Radarr hardlinks it into
   `/data/media/tv` or `/data/media/movies` with proper naming.
5. Jellyfin picks up the new media.

#### Fixing root folders via API

If Radarr's root folder is wrong (e.g. `/data/torrents/movies` instead of
`/data/media/movies`), movies download but never get hardlinked into the
library. Radarr publishes only on host loopback, so these talk to it at
`127.0.0.1` from alpha:

```bash
# Get the Radarr API key from its config
RADARR_KEY=$(ssh root@alpha "grep -oP '(?<=<ApiKey>).*(?=</ApiKey>)' /srv/radarr/config.xml")

# Add the correct root folder
ssh root@alpha "curl -s -X POST \
  -H 'X-Api-Key: $RADARR_KEY' \
  -H 'Content-Type: application/json' \
  -d '{\"path\": \"/data/media/movies\"}' \
  http://127.0.0.1:7878/api/v3/rootfolder"

# Move all movies from the old root folder to the new one
ssh root@alpha "curl -s -H 'X-Api-Key: $RADARR_KEY' http://127.0.0.1:7878/api/v3/movie | \
  jq -c '.[] | select(.rootFolderPath == \"/data/torrents/movies\") | .id' | \
  while read id; do
    movie=\$(curl -s -H \"X-Api-Key: $RADARR_KEY\" http://127.0.0.1:7878/api/v3/movie/\$id)
    updated=\$(echo \"\$movie\" | jq '.path = (.path | gsub(\"/data/torrents/movies\"; \"/data/media/movies\")) | .rootFolderPath = \"/data/media/movies\"')
    curl -s -o /dev/null -w \"Movie \$id: HTTP %{http_code}\n\" -X PUT \
      -H \"X-Api-Key: $RADARR_KEY\" \
      -H 'Content-Type: application/json' \
      -d \"\$updated\" http://127.0.0.1:7878/api/v3/movie/\$id
  done"

# Delete the old root folder (get its ID first)
ssh root@alpha "curl -s -H 'X-Api-Key: $RADARR_KEY' http://127.0.0.1:7878/api/v3/rootfolder | \
  jq '.[] | select(.path == \"/data/torrents/movies\") | .id'"
# Then: curl -X DELETE -H 'X-Api-Key: ...' http://127.0.0.1:7878/api/v3/rootfolder/<id>
```

### VPN credentials

ExpressVPN's manual OpenVPN credentials are one sops secret,
`expressvpn_credentials` in `secrets/common.yaml` (username on line one,
password on line two; the workstations' VPN uses it too). Gluetun wants two
files, so the `prepare-expressvpn-credentials` oneshot splits the decrypted
secret into `/run/expressvpn/user` and `/run/expressvpn/password` (mode 400)
after `sops-nix.service`, and Gluetun and qBittorrent start after it.

## Logins

How each app behind Authentik authenticates a request (the summary is under
[Who is trusted](#who-is-trusted-and-how)):

- Browsers reach `alpha:<port>` on alpha's tailnet IP, where nginx checks
  every request with Authentik's embedded outpost and passes the browser's
  host and port through as `Host`. The outpost lookup pins `Host` and
  `X-Original-URL` to the vhost's own address, so a session for one app can't
  be presented on another's port.
- Authentik (server, worker, Postgres) runs on the `authentik` network. The
  server publishes `127.0.0.1:9000` for nginx. Its login page is
  `http://alpha:9090`, which nginx also serves on the docker bridge for
  Portainer's OAuth calls. The blueprint in `authentik.nix` creates one proxy
  provider and application per protected app, and the `authentik Admins`
  group that's allowed into all of them.
- Sonarr, Radarr and Prowlarr: Forms login, skipped for local addresses
  (nginx and the `arr` network), so the browser only sees Authentik's.
- xyOps: trusted headers (username, name, email, groups) from its network's
  gateway; see [xyOps](#login-and-how-xyops-sync-logs-in).
- File Browser: trusted headers (the username, plus a role header that makes
  every user Authentik lets in an admin) from anyone who can connect, hence
  its own network and loopback-only publish.
- qBittorrent can't turn its login off, so `arr.nix` sets its "bypass
  authentication for whitelisted subnets" option to the `arr` network
  (`172.30.1.0/24`) on every start (qBittorrent rewrites its config on exit).
- Portainer: OAuth, below.

To put another app behind Authentik, publish its port on `127.0.0.1` at the
port browsers will use and add a line to `services` in `authentik.nix`, e.g.
`bazarr = app "Bazarr" 6767;`. The attribute name becomes the Authentik slug
and the [dashboard-icons](https://github.com/homarr-labs/dashboard-icons) name.
Apps with their own login that should skip Authentik go in `openServices`
(tailnet only, no forward auth). Add the app to Homepage's `services.yaml` in
`homepage/default.nix` as well.

### Portainer OAuth

Portainer CE can't log in from a proxy header, so it uses Authentik as an
OAuth provider. `authentik.nix` creates the provider (client ID `portainer`,
a hidden "Portainer (OAuth)" app). Portainer keeps settings in its database,
so the `portainer-settings` service in `portainer.nix` logs in through the API
as the local `admin` on every start and applies:

- OAuth as the login method, with SSO on, so "Login with OAuth" reuses your
  Authentik session;
- the client secret, from the sops secret `portainer_oauth_client_secret`;
- the admin users in `admins` (`akadmin`). Portainer CE can't assign roles
  from OAuth, so they're created as administrators up front, and the first
  OAuth login matches them by username.

The local `admin` password is the sops secret `portainer_admin_password`. On a
fresh install Portainer creates `admin` with it; `admin` can still log in with
it if Authentik is down. Check the result with
`journalctl -u portainer-settings`.

Port 9443 is usually Portainer's HTTPS port; here it's plain HTTP (nginx to
Portainer's `:9000`), because over HTTPS Portainer marks its session cookie
`Secure` and the browser drops it on the `http://` ingress.

### Before leaving Tailscale

The firewall admits nginx only on `tailscale0`, which keeps the services off
the LAN. Off the tailnet, traffic would also no longer be encrypted: Authentik's password and session cookies would cross the network
in plain HTTP. Both are solved by one change: a domain, HTTPS with a wildcard
certificate, and one subdomain per app on port 443 (`listen`/`serverName` plus
`enableACME`/`forceSSL` per vhost). With one port for everything, the apps
could also go back to publishing on their own port numbers.

## Storage and mounts

### alpha's disk

`modules/nixos/homelab/disko.nix`, applied by `reimage`:

- GPT with a 512 MB ESP (`/boot`, vfat);
- the rest is LUKS (`cryptroot`, discards allowed) holding an LVM volume group
  `pool` with 4 GB of swap (also the hibernation resume device) and an ext4
  root on the remaining space. zswap is on.

The device is set per host (`disko.devices.disk.main.device`; `/dev/vda` for
alpha's VM). Everything, service state and media alike, is on that one
encrypted root: app state under `/srv/<service>`, shared media under
`/srv/data`. The repo doesn't declare any backups of `/srv`; a reimage wipes
it.

### /mnt/zach_nas (all hosts)

`modules/nixos/optional/zach-nas.nix` mounts Zach's NAS over SMB at
`/mnt/zach_nas`, once Tailscale is up. The share address and credentials are
sops secrets in `secrets/common.yaml`. It's imported by all three hosts for
now (whether workstations need it is an open question). On alpha it's the
destination for xyOps mirror jobs. It mounts with `cache=none`, because the
link only drains a few MB/s and buffered writes from a large copy would stall
every writing process on the box.

### /mnt/alpha_data (workstations)

`modules/nixos/workstation/mount-alpha-data.nix` mounts alpha's `/srv/data`
on every workstation over SSHFS, as `root@alpha` with
`~trace/.ssh/tailscale_ed25519`. alpha's ed25519 host key is pinned in that
file and checked strictly. `reimage` restores the same host key from
`secrets/homelab.yaml`, so the pin survives a reinstall. This and
deploy-rs are the only users of alpha's root SSH login.

## Secrets

alpha decrypts `secrets/common.yaml` and `secrets/homelab.yaml` with the
homelab age key at `/var/lib/sops-nix/key.txt`. Each service declares its own
secrets with `sopsFile`; containers get them through `sops.templates` env
files or bind-mounted secret files. Decrypted files live on tmpfs
(`/run/secrets`); app databases that hold secrets of their own (Portainer's,
Authentik's Postgres) are on disk, inside LUKS. See [secrets.md](secrets.md).

## Deploying and reimaging

Day-to-day changes go out with `deploy .#alpha` from the dev shell: deploy-rs
builds locally, copies the closure as `root@alpha` over the tailnet, and
activates it with magic rollback.

A full reinstall uses `reimage`; the procedure, and the checklist for
afterwards (Tailscale name, `hardware.nix`, service data), are in
[Adding a homelab node](adding-a-homelab-node.md#after-a-reimage).

### Moving to bare metal

alpha's config still describes the VM: `hardware.nix` uses the QEMU guest
profile, the disk is `/dev/vda`, and Homepage's resources widget reads
interface `enp1s0`. For the move:

- set `disko.devices.disk.main.device` to the real disk;
- `reimage` regenerates `hardware.nix` from the machine;
- update `network:` in `widgetsYaml` in `homepage/default.nix` to the real
  interface name;
- run the [after-reimage checklist](adding-a-homelab-node.md#after-a-reimage)
  (the tailnet IP will change unless you pin it);
- keep a console (keyboard and monitor, or a network KVM) for the LUKS
  passphrase.
