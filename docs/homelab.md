# The Homelab

This document walks through `alpha`, the homelab server defined in this repo, and
the services it runs. It's meant for anyone reading the repo for the first
time — a tour of how the pieces fit together, not a spec.

## What alpha is

`alpha` is a NixOS host that serves as the homelab server. Like every machine in this
flake, it's defined entirely declaratively: `hosts/homelab/alpha/default.nix`
describes the host, and it pulls in a handful of optional modules from
`modules/nixos/optional/` to get its actual workload — Jellyfin, Immich, RomM, a
dashboard, a VPN-gated download/automation stack, Portainer, File Browser,
xyOps for scheduled file mirroring,
and Authentik as the single sign-on in front of the admin apps.

It's provisioned with `nixos-anywhere` via disko (see
[`adding-a-homelab-node.md`](adding-a-homelab-node.md) for the full
provisioning walkthrough), so the disk layout — GPT, EFI system partition, a
LUKS-encrypted root, and an LVM volume group carved into swap and root — is
itself just Nix config (`modules/nixos/optional/disko.nix`). There's no
manual partitioning step, and re-imaging the box reproduces the same layout
every time.

`alpha` is built with the `mkHomelabHost` builder in `flake.nix`, which is
deliberately minimal compared to the workstation builder: no home-manager, no
desktop environment, just core NixOS, Docker, sops, Tailscale, and disko.
Management is over SSH (as root, over the tailnet) rather than a local
session.

## Architecture overview

Nothing on alpha is exposed to the public internet. Every service is reached
over Tailscale, and all outbound download traffic is forced through a VPN
tunnel with a kill switch. The high-level shape looks like this:

```
Tailscale clients
      |
      v
  alpha (host)
      |
      |  Open: no login, or the app's own
      +-- Homepage (:3000)
      +-- Jellyfin (:8096)            -- reads /srv/data/media
      +-- Immich (:2283)
      +-- RomM (:8085)                -- reads /srv/data/roms
      +-- Seerr (:5055)
      +-- FlareSolverr (:8191)
      +-- Gluetun control API (:8000)
      |
      |  Behind Authentik: every request is checked first
      +-- nginx (host) ---- Authentik (login :9090; server, worker, Postgres)
            |
            +-- Sonarr (:8989)
            +-- Radarr (:7878)
            +-- Prowlarr (:9696)
            +-- File Browser (:8082)
            +-- Portainer (:9443)    -- also signs in to Authentik over OAuth
            +-- xyOps (:5522)        -- scheduled file mirrors (rclone)
            +-- qBittorrent (:8080)
                  |
                  +-- runs inside Gluetun (ExpressVPN), the VPN gateway container
```

The open services talk to the outside world directly (still only reachable
over Tailscale, but with no VPN in the path). The seven apps behind Authentik
are reached through nginx on alpha, which asks Authentik about each request
before passing it on; see [Logins: Authentik only](#logins-authentik-only).
qBittorrent runs inside Gluetun's network namespace, so it physically cannot
send traffic anywhere except through the VPN tunnel. More on that below.

## Container strategy

Every service on alpha runs as a Docker container, declared through NixOS's
`virtualisation.oci-containers` option rather than native NixOS service
modules (e.g. `services.jellyfin`, `services.immich`). This is deliberate:
the upstream images are what's documented by each project, container images
are portable if alpha ever gets replaced or the stack moves to another host,
and debugging a container (`docker logs`, `docker exec`) looks the same
regardless of which service is misbehaving. The tradeoff is that NixOS isn't
managing the application directly — just the container runtime and its
configuration — but for a homelab that's a reasonable trade for staying
close to upstream.

The one exception is nginx, the reverse proxy in front of the Authentik-protected
apps (see [Logins: Authentik only](#logins-authentik-only)). It's
infrastructure rather than an app, so it runs as NixOS's `services.nginx`: its
config is checked when the system is built, changes apply with a reload
instead of a restart, and it gets HTTPS certificates through NixOS's ACME
support when that's needed.

`modules/nixos/core/docker.nix` configures the daemon itself, and notably
does *not* start it on boot (`enableOnBoot = false`) — it starts on-demand
via socket activation, so the daemon only has to come up once something
actually asks for it. On alpha that's at boot anyway, because every
container's systemd unit depends on Docker. The same file declares
`homelab.dockerBridge`, the host's address on Docker's `docker0` network
(`172.17.0.1`), and configures Docker with it; modules read the address from
there instead of typing it out.

Each service module follows the same basic shape: define one or more
containers in `virtualisation.oci-containers.containers`, create any host
directories they need under `/srv/<service>` via `systemd.tmpfiles.rules`,
and open the ports they need in `networking.firewall.allowedTCPPorts`.

## Jellyfin

`modules/nixos/optional/jellyfin.nix` runs a single `jellyfin/jellyfin`
container, publishing the web UI on `8096`. Its config and transcoding cache
live under `/srv/jellyfin`, and it mounts `/srv/data/media/movies` and
`/srv/data/media/tv` read-only — Jellyfin's only job is to serve media that
something else has already organized onto disk, so it never needs write
access to the library.

## Immich

`modules/nixos/optional/immich.nix` is the most involved of the standalone
services: it's four containers working together — `immich-server` (the API
and web UI, published on `2283`), `immich-machine-learning` (face/object
recognition, no published port), `immich-redis`, and `immich-postgres`
(using a Postgres image bundled with the `pgvector`/`vectorchord` extensions
Immich needs for similarity search).

These four don't talk to each other over the host network — a systemd
oneshot (`init-immich-network`) creates a dedicated Docker bridge network
named `immich` before any of the containers start, and all four join it with
`--network=immich`. Inside that network they address each other by container
name (`immich-postgres`, `immich-redis`), so the only port that needs
publishing to the host is the one the user actually hits (`2283`). Uploaded
photos land in `/srv/immich/upload`; Postgres data lives in
`/srv/immich/postgres`.

## RomM

`modules/nixos/optional/romm.nix` runs [RomM](https://romm.app/), a retro game
library: it scans a ROM folder, pulls cover art and metadata, and plays games
in the browser with [EmulatorJS](https://emulatorjs.org/), saving saves and
states back to the server so they follow you between devices. (The standalone
`linuxserver/emulatorjs` image is deprecated; EmulatorJS's own docs point to
RomM.) It's published on `8085` with RomM's own login: the first visit
creates the admin account.

Like Immich, it's two containers on a dedicated `romm` Docker network created
by `init-romm-network`: `romm` (web UI, API, and a bundled Redis for its task
queue) and `romm-db` (MariaDB). RomM exits if the database isn't ready on
first boot, and systemd restarts it until it connects. The database password,
MariaDB's root password and `ROMM_AUTH_SECRET_KEY` are sops secrets
(`romm_db_password`, `romm_db_root_password`, `romm_auth_secret_key`), fed in
through sops templates.

ROMs go in `/srv/data/roms/<platform>/`, using RomM's
[platform folder names](https://docs.romm.app/latest/Getting-Started/Folder-Structure/)
(`gba`, `snes`, `n64`, `psx`, ...). File Browser already mounts `/srv`, so
uploading there works. That folder is mounted at `/romm/library/roms`, inside
`/srv/romm/library`, so firmware RomM stores under `library/bios` stays out
of the ROM folder. After adding files, run a scan from RomM's UI. State lives
under `/srv/romm` (`assets` for saves and states, `resources` for scraped
art, `config`, `redis-data`, `db`).

Metadata comes from Hasheous, which needs no API key. IGDB, ScreenScraper,
RetroAchievements and SteamGridDB give better results but need accounts; their
keys would go in as more sops secrets.

PSP games need HTTPS (the `ppsspp` core uses `SharedArrayBuffer`, which
browsers only allow in secure contexts), so they won't run until alpha has
the domain and certificate described in
[Before leaving Tailscale](#before-leaving-tailscale). Emulation itself runs
in the browser tab, not on alpha.

## xyOps

`modules/nixos/optional/xyops.nix` runs [xyOps](https://xyops.io/), the
successor to [Cronicle](https://github.com/jhuckaby/Cronicle) by the same
author, as a scheduler for file copies. Each job copies one folder to
another with [rclone](https://rclone.org/), on a schedule or by hand. The UI
lists every job and its next run, shows a live progress bar, speed and log
for a running job, and keeps the history of past runs. It's at
`http://alpha:5522`, behind Authentik.

It's one container (`ghcr.io/pixlcore/xyops`), the conductor (web UI, API,
scheduler), with its worker (xySat) running inside the same container
(`XYOPS_xysat_local`). So jobs run inside the container, and see the host
folders it mounts at the same paths:

- `/srv/data`
- `/mnt`, mounted `rslave` so shares mounted after the container starts
  (Zach's NAS at `/mnt/zach_nas`, mounted by `smb.nix` once Tailscale is up)
  appear in it without a restart.

State lives under `/srv/xyops` (`data`, `conf`, `logs`).

### The Mirror plugin

Jobs use a plugin defined in `xyops.nix`, "Mirror", with four fields: source,
destination, mode, and extra rclone flags. Its command is a small script
from the Nix store (`xyops-mirror`). The container mounts the host's
`/nix/store` read-only, so rclone doesn't need to be in the image. The
script runs rclone and turns its stats into xyOps's progress bar and status
line ("12 GiB of 40 GiB · 45 MiB/s · 120/800 files"). It runs as uid 1000,
gid 100, so copied files belong to the same user as the rest of `/srv/data`
and the SMB mount.

- **Mirror (`sync`)** makes the destination identical to the source,
  deleting files at the destination that aren't in the source.
- **Copy (`copy`)** only adds and updates files, never deletes.

### Interrupted jobs

rclone skips files already at the destination, so running a job again
carries on where the last run stopped. A file that was only partly copied
starts over. Every job has these limits:

- one run at a time, with one more waiting behind it
- up to 5 retries, 5 minutes apart, after a failure. That covers rclone
  errors, a run cut off by a container or host restart, and a worker that
  stopped reporting.
- scheduled jobs also have catch-up on: a run that should have happened
  while alpha or xyOps was down happens when it's back.

A run you abort by hand isn't retried.

### Jobs in git and jobs in the UI

Jobs can be declared in Nix, or made in the UI. Both kinds work at the same
time:

- **Declared** in `homelab.xyops.jobs` (in `hosts/homelab/alpha/default.nix`).
  The `xyops-sync` service pushes them into xyOps through its API whenever
  the container starts, or the declared jobs change. Their xyOps IDs are the
  attribute name with a `nix` prefix. Edits made to them in the UI are
  reverted, and removing one from Nix deletes it from xyOps (unless it's
  running; then it's retried next time).
- **Made in the UI** (New Event, plugin "Mirror"). `xyops-sync` never
  touches these, since UI-made IDs never start with `nix`. Good for
  short-lived jobs that shouldn't be in git; delete them in the UI when
  you're done.

`xyops-sync` also creates and updates the Mirror plugin itself. A declared
job looks like:

```nix
homelab.xyops.jobs.photos = {
  source = "/srv/data/photos";
  destination = "/mnt/zach_nas/photos";
  mode = "sync"; # or "copy"
  schedule = { hours = [ 3 ]; minutes = [ 0 ]; }; # daily at 03:00 UTC; null = by hand only
  flags = [ "--exclude" "*.tmp" ];
};
```

`schedule` takes xyOps's fields (`years`, `months`, `days`, `weekdays`,
`hours`, `minutes`; leave one out to mean "every"). Times are UTC, like the
container's `TZ`.

### How xyops-sync logs in

`xyops-sync` needs an admin session, and gets one the way nginx gets yours:
it connects from the bridge address (`172.17.0.1`) and sends Authentik-style
headers naming a `nix-sync` user in `authentik Admins`. xyOps trusts those
headers from that address (see [Login](#login)), so there's no API key or
password to create or store. `nix-sync` shows up under **Users** after the
first run. Each run logs out when it's done.

Check the result with `journalctl -u xyops-sync`.

### Login

xyOps logs in whoever nginx says Authentik let in (`sso.json`, generated in
`xyops.nix` and mounted read-only). It only accepts those headers from
`172.17.0.1`, the address nginx's requests arrive from. xyOps checks the
connection's own address, not a forwarded header, so other containers can't
pretend to be nginx. Members of `authentik Admins` get the xyOps admin
privilege. xyOps's own `admin`/`admin` account from first start can't be used
while SSO is on; it can be deleted under **Users**.

Updating: change the pinned image tag and digest in `xyops.nix`, after reading
the [release notes](https://github.com/pixlcore/xyops/releases).

## Homepage

`modules/nixos/optional/homepage.nix` runs the
[gethomepage/homepage](https://gethomepage.dev/) dashboard — a single
container, published on `3000`, that renders a landing page listing every
service on the box. Its configuration is a handful of YAML files
(`services.yaml`, `widgets.yaml`, `settings.yaml`, `bookmarks.yaml`)
generated at build time with `pkgs.writeText` and bind-mounted read-only into
the container — so the dashboard layout is itself part of the Nix
configuration rather than something edited by hand on the box.

The interesting bit is the Docker socket mount: Homepage gets read-only
access to `/var/run/docker.sock` (plus `/sys` for resource stats), which lets
it show live container status and CPU/memory stats for each service by
matching the `container:` field in its config to the actual Docker container
name, rather than just linking out to a URL and hoping the service is up.
The dashboard is styled dark with a slate accent and a blurred background
image, and groups services into rows ("Media" for Jellyfin/Immich/RomM,
"Downloads" for the arr stack, "Network" for Portainer, File Browser, xyOps,
Authentik and Gluetun) plus a bookmarks section linking out to the Tailscale
admin console.

## The VPN + arr stack

This is the most structurally interesting piece, defined in
`modules/nixos/optional/arr.nix`. The goal: automate TV/movie downloads
without ever letting that traffic leave the box unencrypted or outside the
VPN, even if the VPN connection drops.

### Gluetun as the gateway

[Gluetun](https://github.com/qdm12/gluetun) is a container whose entire job
is to be a VPN gateway with a built-in kill switch. It connects out to
ExpressVPN over OpenVPN, and once it's up, its iptables rules block all
egress from its network namespace that isn't going through the tunnel. If
the VPN drops, outbound traffic simply stops — there's no fallback to a
direct connection.

Only qBittorrent shares Gluetun's network namespace — it's started with
`--network=container:gluetun`, so it shares Gluetun's network stack: same
IP, same interfaces, same iptables rules. The kill switch applies to
qBittorrent unconditionally: if the VPN drops, its traffic simply stops.
This is also why only Gluetun's container definition publishes qBittorrent's
port (`8080`) — a container sharing another's network namespace can't
publish its own ports.

The other arr containers — Prowlarr, Sonarr, Radarr, Seerr, and
FlareSolverr — run with their own network namespaces and are *not* behind
the VPN. This is intentional: these services don't handle torrent traffic
directly, they only manage and search. The only container that actually
downloads content is qBittorrent, so it's the only one that needs VPN
protection.

Because tailnet clients need to reach qBittorrent's web UI through the VPN
container, Gluetun is configured with
`FIREWALL_OUTBOUND_SUBNETS=192.168.1.0/24,100.64.0.0/10` — the LAN range
for local access and the CGNAT range Tailscale uses for its virtual
addresses. That's the carve-out in the kill switch: it whitelists traffic
to and from these subnets, so `alpha:8080` still works over Tailscale and
the LAN, while nothing else gets a path around the VPN.

### The services themselves

- **Seerr** is the request frontend — users browse and request movies/TV
  here, and it forwards requests to Radarr/Sonarr.
- **Prowlarr** is the indexer manager — it holds the list of torrent
  indexers and pushes them down to Sonarr and Radarr.
- **Sonarr** and **Radarr** are the automation layer for TV and movies
  respectively — they search indexers (via Prowlarr), decide what to grab,
  send it to qBittorrent, and organize the result into the library.
- **FlareSolverr** solves CAPTCHAs for indexers that require it.
- **qBittorrent** is the torrent client, downloading into
  `/srv/data/torrents` (categorized into `movies/` and `tv/` subdirectories).

Since only qBittorrent shares Gluetun's network namespace, the other
services address qBittorrent via `alpha:8080` (the host), and address each
other the same way — `alpha:9696` for Prowlarr, `alpha:8989` for Sonarr,
and so on. Seerr addresses Radarr and Sonarr by hostname as well since it
runs in its own namespace.

### Media directory layout and hardlinks

qBittorrent, Sonarr and Radarr all mount `/srv/data` at `/data` inside the
container (Jellyfin mounts just the two media folders, read-only, at
`/media/movies` and `/media/tv`). This matters because Sonarr and Radarr
don't copy completed downloads into the library — they hardlink them,
which is instant and uses no extra disk space, but only works when source
and destination are on the same filesystem. Giving every container the same `/srv/data` mount
means a hardlink made inside one container's filesystem view lands on the
same physical files another container sees.

The directory structure under `/srv/data`:

```
/srv/data/
├── torrents/          # qBittorrent downloads here
│   ├── movies/        # via qBittorrent category "radarr"
│   └── tv/            # via qBittorrent category "tv-sonarr"
└── media/             # Jellyfin reads from here
    ├── movies/        # Radarr hardlinks completed movies here
    └── tv/            # Sonarr hardlinks completed TV here
```

The full flow:

1. Prowlarr pushes indexers to Sonarr and Radarr.
2. Sonarr/Radarr search for wanted content and send grabs to qBittorrent.
3. qBittorrent downloads into `/data/torrents/movies` or `/data/torrents/tv`
   (based on the category assigned by the requesting app), through the VPN.
4. Once a download completes, Sonarr/Radarr hardlink the finished files
   into `/data/media/tv` or `/data/media/movies` with proper naming.
5. Jellyfin, mounting those same host folders read-only, picks up the new
   media with no extra step.

### Post-deploy web UI configuration

The Nix config declares containers and volume mounts, but the apps
themselves need to be configured through their web UIs after first
deploy. This is required — without it, downloads won't land in the right
directories and Radarr/Sonarr won't hardlink into the media library.

**Inter-service addressing:** every arr container runs in its own network
namespace with `--add-host=alpha:host-gateway`, so `localhost` inside a
container is the container itself — not the host. Use `alpha` as the
hostname when configuring one service to talk to another. The one exception
is qBittorrent, which shares Gluetun's network namespace (not its own).

**qBittorrent** (`alpha:8080`):
- No login: Authentik handles it (see [Logins: Authentik only](#logins-authentik-only))
- Settings > Downloads > **Default Torrent Management Mode: Automatic** —
  this is critical; in Manual mode qBittorrent ignores category save paths
  and dumps everything into the default directory
- Default save path: `/data/torrents`
- Create category `radarr` with save path `/data/torrents/movies`
- Create category `tv-sonarr` with save path `/data/torrents/tv`

**Radarr** (`alpha:7878`):
- Root folder: `/data/media/movies` (NOT `/data/torrents/movies`)
- Download client: qBittorrent at `alpha:8080`, category `radarr` (no
  username, password or API key needed)

**Sonarr** (`alpha:8989`):
- Root folder: `/data/media/tv` (NOT `/data/torrents/tv`)
- Download client: qBittorrent at `alpha:8080`, category `tv-sonarr` (no
  username, password or API key needed)

**Prowlarr** (`alpha:9696`):
- Add indexers here, then add Sonarr (`alpha:8989`) and Radarr
  (`alpha:7878`) as apps — Prowlarr pushes indexers to both automatically
- Prowlarr needs the API keys from Sonarr and Radarr to sync (find them
  in each app under Settings > General > API Key)

**Seerr** (`alpha:5055`):
- Add Radarr server (host: `alpha`, port: `7878`) with root folder
  `/data/media/movies` and **set it as default**
- Add Sonarr server (host: `alpha`, port: `8989`) with root folder
  `/data/media/tv` and **set it as default**

#### Fixing root folders via API

If Radarr's root folder is wrong (e.g. set to `/data/torrents/movies`
instead of `/data/media/movies`), existing movies will download but never
get hardlinked to the media library. To fix (Radarr publishes its port only
on the docker bridge, so these talk to it at `172.17.0.1` from alpha itself):

```bash
# Get the Radarr API key from its config
RADARR_KEY=$(ssh root@alpha "grep -oP '(?<=<ApiKey>).*(?=</ApiKey>)' /srv/radarr/config.xml")

# Add the correct root folder
ssh root@alpha "curl -s -X POST \
  -H 'X-Api-Key: $RADARR_KEY' \
  -H 'Content-Type: application/json' \
  -d '{\"path\": \"/data/media/movies\"}' \
  http://172.17.0.1:7878/api/v3/rootfolder"

# Move all movies from the old root folder to the new one
ssh root@alpha "curl -s -H 'X-Api-Key: $RADARR_KEY' http://172.17.0.1:7878/api/v3/movie | \
  jq -c '.[] | select(.rootFolderPath == \"/data/torrents/movies\") | .id' | \
  while read id; do
    movie=\$(curl -s -H \"X-Api-Key: $RADARR_KEY\" http://172.17.0.1:7878/api/v3/movie/\$id)
    updated=\$(echo \"\$movie\" | jq '.path = (.path | gsub(\"/data/torrents/movies\"; \"/data/media/movies\")) | .rootFolderPath = \"/data/media/movies\"')
    curl -s -o /dev/null -w \"Movie \$id: HTTP %{http_code}\n\" -X PUT \
      -H \"X-Api-Key: $RADARR_KEY\" \
      -H 'Content-Type: application/json' \
      -d \"\$updated\" http://172.17.0.1:7878/api/v3/movie/\$id
  done"

# Delete the old root folder (get its ID first)
ssh root@alpha "curl -s -H 'X-Api-Key: $RADARR_KEY' http://172.17.0.1:7878/api/v3/rootfolder | \
  jq '.[] | select(.path == \"/data/torrents/movies\") | .id'"
# Then: curl -X DELETE -H 'X-Api-Key: ...' http://172.17.0.1:7878/api/v3/rootfolder/<id>
```

### Secrets for the VPN

ExpressVPN's manual OpenVPN credentials are stored as a single sops secret,
`expressvpn_credentials` — a two-line file, username on line one, password
on line two (see [`secrets.md`](secrets.md) for how sops-nix decryption
works in general). Gluetun wants these as two separate files, so `arr.nix`
defines a systemd oneshot, `prepare-expressvpn-credentials`, that runs after
`sops-nix.service` and splits the decrypted secret into
`/run/expressvpn/user` and `/run/expressvpn/password` with restrictive
permissions. Gluetun and qBittorrent are ordered to start after that
oneshot, so credentials are always in place before anything tries to use
them.

### Logins: Authentik only

qBittorrent, Sonarr, Radarr, Prowlarr, File Browser and xyOps have no login of their
own, and Portainer signs in through Authentik. Authentik is the only login:

- Each app publishes its port only on the docker bridge (`172.17.0.1`), so
  containers still reach each other at `alpha:<port>`. The bridge address is
  declared once, as `homelab.dockerBridge` in `modules/nixos/core/docker.nix`,
  which also configures Docker with it; modules read it from there.
- Browsers reach the same `alpha:<port>` on alpha's Tailscale IP, where the
  host's nginx (`services.nginx` in `authentik.nix`) listens. It checks every
  request with Authentik and passes the browser's host and port through as
  `Host`. Nothing reaches the apps from outside without signing in to
  Authentik.
- Authentik itself (server, worker, Postgres) runs as containers on the
  `authentik` Docker network. The server publishes its HTTP port on
  `127.0.0.1:9000` for nginx only. Its login page is `http://alpha:9090`.
- Sonarr, Radarr and Prowlarr use the `External` auth method (set with the
  `<APP>__AUTH__METHOD` env var), meaning the proxy handles login.
- xyOps uses proxy auth too ("trusted headers"): nginx sends the Authentik
  username, name, email and groups, and xyOps logs that user in, creating it
  on first visit. Members of `authentik Admins` become xyOps admins. See
  [xyOps](#xyops).
- File Browser uses proxy auth: nginx sends the Authentik username, and
  File Browser logs that user in, creating it on first visit. nginx also sends
  a role header that makes every user Authentik lets in an admin.
- qBittorrent can't turn its login off, so `arr.nix` enables its "bypass
  authentication for whitelisted subnets" option for `172.17.0.1/32` on every
  start. Every request reaching it comes from that address, because docker's
  port proxy rewrites the source.

The tradeoff: anything running on alpha (another container, a host process)
can use these apps without a password. Prowlarr and Seerr still connect to
Sonarr and Radarr with their API keys, as the apps' APIs require.

To put another app behind Authentik, publish its port on
`homelab.dockerBridge` and add one line to `services` in `authentik.nix`, e.g.
`bazarr = app "Bazarr" 6767;`. The attribute name becomes the Authentik slug
and the [dashboard-icons](https://github.com/homarr-labs/dashboard-icons) icon
name. The blueprint creates the provider and application and lets the
`authentik Admins` group in.

#### Before leaving Tailscale

nginx binds the protected ports to alpha's Tailscale IP (`ingressIP` in
`authentik.nix`), because Linux won't let it listen on `0.0.0.0:<port>` while
Docker holds `172.17.0.1:<port>` for container-to-container traffic. The
`ip_nonlocal_bind` sysctl lets it bind before Tailscale has the address at
boot. Off the tailnet, traffic is also no longer encrypted: Authentik's
password and session cookies would cross the network in plain HTTP. One change
solves both: a domain, HTTPS with a wildcard certificate, and one subdomain
per app on port 443 (`listen`/`serverName` plus `enableACME`/`forceSSL` in
each nginx vhost). Until then, `ingressIP` and the sysctl stay.

### Portainer OAuth

Portainer CE can't log in from a proxy header, so it uses Authentik as an
OAuth provider. `authentik.nix` creates the provider (client ID `portainer`,
hidden "Portainer (OAuth)" app). `portainer.nix` configures Portainer's side:
Portainer keeps settings in its database, so the `portainer-settings` service
logs in through the API as the local `admin` on every start and applies:

- OAuth as the login method, with SSO on, so "Login with OAuth" reuses your
  Authentik session instead of asking again
- the client secret, from the sops secret `portainer_oauth_client_secret`
- the admin users listed in `admins` (`akadmin`). Portainer CE can't assign
  roles from OAuth, so they're created as administrators up front, and the
  first OAuth login matches them by username.

The local `admin` password is the sops secret `portainer_admin_password`.
On a fresh install Portainer creates `admin` with it (`--admin-password-file`);
on an existing one it must match the current password. `admin` can still log
in with that password if Authentik is down.

Check the result with `journalctl -u portainer-settings`.

## Secrets management more broadly

All of alpha's secrets — ExpressVPN credentials, the Tailscale auth key,
the Immich and Authentik database passwords, Authentik's secret key and
bootstrap password, Portainer's admin password and OAuth client secret, SSH
keys — are encrypted at rest with [sops-nix](https://github.com/Mic92/sops-nix)
using age, committed to `secrets/secrets.yaml`, and declared in
`modules/nixos/core/sops.nix`. At boot, sops-nix decrypts them (using an age
key that lives outside of git) and places the plaintext at
`/run/secrets/<name>` — a tmpfs, so nothing decrypted ever touches disk. For
a homelab node like alpha, that age key is copied into place automatically
during provisioning (via `nixos-anywhere --extra-files`), so a fresh reimage
doesn't need a manual key-restore step the way a workstation reimage does.
Full details, including how to add a new secret or rotate keys, are in
[`secrets.md`](secrets.md).

## Networking model

Three boundaries are doing work here, and it's worth being explicit about
which problem each one solves:

- **Tailscale** (`modules/nixos/core/tailscale.nix`) is how you reach alpha.
  SSH is only open on the tailnet, and the Authentik-protected apps bind only
  to alpha's Tailscale IP. The ports in each module's `allowedTCPPorts`
  (Homepage, Jellyfin, Immich, Seerr, FlareSolverr, Gluetun's API, Authentik's
  login) are open on every interface, though, so they're also reachable from
  alpha's local network. Today that's the private network of the VM host
  alpha runs on (`192.168.122.0/24`); on physical hardware it would be your
  LAN. Nothing is forwarded from the public internet.
- **Authentik** (`authentik.nix`) controls who can use the admin apps
  (Sonarr, Radarr, Prowlarr, qBittorrent, File Browser, Portainer, xyOps): nginx
  asks it about every request. It doesn't depend on Tailscale, so it keeps
  protecting them if alpha ever leaves the tailnet (after the HTTPS move
  described in [Before leaving Tailscale](#before-leaving-tailscale)).
- **Gluetun/ExpressVPN** controls where alpha's torrent traffic goes. Only
  qBittorrent shares Gluetun's network namespace, so it's the only container
  whose traffic is forced through the VPN tunnel. The kill switch guarantees
  a dropped VPN means no torrent traffic rather than a silent fallback to a
  direct connection. The other arr services (Prowlarr, Sonarr, Radarr, etc.)
  run outside the VPN — they don't handle torrent data directly.

In short: you can only get *to* alpha's services via Tailscale, and alpha's
torrent client can only get *out* via the VPN. Neither boundary depends on
the other, which is why the one exception — whitelisting the LAN and
Tailscale's CGNAT range through Gluetun's kill switch — is scoped as
narrowly as possible, just enough to let local and tailnet clients reach
qBittorrent's web UI without opening up general egress.

## Deploying and re-imaging

Day-to-day config changes go out with `deploy-rs`: the `deploy` command
(from the dev shell) builds the new system closure locally, copies it to
alpha over SSH as root (reachable only over Tailscale), and activates it
with magic rollback — if the SSH connection is lost right after activation,
deploy-rs automatically reverts, so a bad config can't permanently lock you
out. This is roughly what `nixos-rebuild switch` would do run locally, just
orchestrated remotely.

For a full reinstall — new hardware, a wiped disk, or recovering from a
botched deploy — there's `reimage`, also a dev shell command, wrapping
`nixos-anywhere`. It prompts once for a passphrase (used for both LUKS
encryption and the initial user/root passwords), copies the local sops age
key into the target so secrets can decrypt on first boot, and lets disko and
nixos-anywhere handle partitioning, installation, and reboot end to end.
Nothing from that process is stored in version control — the passphrase is
typed interactively and discarded, and the age key is injected as an extra
file rather than baked into the image.

The full step-by-step for bringing up a brand new homelab node — flashing
the installer ISO, booting it, running `nixos-anywhere` for
the first time — lives in
[`adding-a-homelab-node.md`](adding-a-homelab-node.md); this section covers
the steady-state case of a node that's already up.
