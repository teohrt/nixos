# The Homelab

This document walks through `alpha`, the homelab server defined in this repo, and
the services it runs. It's meant for anyone reading the repo for the first
time — a tour of how the pieces fit together, not a spec.

## What alpha is

`alpha` is a NixOS host that serves as the homelab server. Like every machine in this
flake, it's defined entirely declaratively: `hosts/homelab/alpha/default.nix`
describes the host, and it pulls in a handful of optional modules from
`modules/nixos/optional/` to get its actual workload — Jellyfin, Immich, a
dashboard, and a VPN-gated download/automation stack.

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
      +-- Homepage (:3000)        -- direct, no VPN
      +-- Jellyfin (:8096)        -- direct, no VPN, reads /srv/media
      +-- Immich (:2283)          -- direct, no VPN
      |
      +-- Gluetun (ExpressVPN)    -- VPN gateway container
            |
            +-- qBittorrent       (:8080 via gluetun)
            +-- Prowlarr          (:9696 via gluetun)
            +-- Sonarr            (:8989 via gluetun)
            +-- Radarr            (:7878 via gluetun)
```

The top half — Homepage, Jellyfin, Immich — talks to the outside world
directly (still only reachable over Tailscale, but with no VPN in the path).
The bottom half — the download/automation stack — is wired so that it
physically cannot send traffic anywhere except through the VPN tunnel. More
on that below.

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

`modules/nixos/core/docker.nix` configures the daemon itself, and notably
does *not* start it on boot (`enableOnBoot = false`) — it starts on-demand
via socket activation, so the daemon only has to come up once something
actually asks for it.

Each service module follows the same basic shape: define one or more
containers in `virtualisation.oci-containers.containers`, create any host
directories they need under `/srv/<service>` via `systemd.tmpfiles.rules`,
and open the ports they need in `networking.firewall.allowedTCPPorts`.

## Jellyfin

`modules/nixos/optional/jellyfin.nix` runs a single `jellyfin/jellyfin`
container, publishing the web UI on `8096`. Its config and transcoding cache
live under `/srv/jellyfin`, and it mounts `/srv/media/movies` and
`/srv/media/tv` read-only — Jellyfin's only job is to serve media that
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
image, and groups services into rows ("Services" for Jellyfin/Immich,
"Downloads" for the arr stack) plus a bookmarks section linking out to the
Tailscale admin console.

## The VPN + arr stack

This is the newest and most structurally interesting piece, defined in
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

The four application containers — qBittorrent, Sonarr, Radarr, and
Prowlarr — don't get their own network namespace at all. Each is started
with `--network=container:gluetun`, so they share Gluetun's network stack
entirely: same IP, same interfaces, same iptables rules. There's no separate
"allow this container but not that one" configuration to get wrong — they
are *inside* Gluetun's namespace, so the kill switch applies to them
unconditionally. This is also why only Gluetun's container definition
publishes ports (`8080`, `8989`, `7878`, `9696`) — a container sharing
another's network namespace can't publish its own ports, and doesn't need
to, since it's already reachable on Gluetun's.

Because tailnet clients need to reach those web UIs through the VPN
container, Gluetun is configured with
`FIREWALL_OUTBOUND_SUBNETS=100.64.0.0/10` — the CGNAT range Tailscale uses
for its virtual addresses. That's the one carve-out in the kill switch: it
whitelists inbound/outbound traffic to and from the tailnet, so `alpha:8080`
still works over Tailscale, while nothing else gets a path around the VPN.

### The services themselves

- **Prowlarr** is the indexer manager — it holds the list of torrent
  indexers and pushes them down to Sonarr and Radarr.
- **Sonarr** and **Radarr** are the automation layer for TV and movies
  respectively — they search indexers (via Prowlarr), decide what to grab,
  send it to qBittorrent, and organize the result into the library.
- **qBittorrent** is the torrent client, downloading into
  `/srv/media/downloads`.

Since Sonarr, Radarr, Prowlarr, and qBittorrent all share Gluetun's network
namespace, they talk to each other over `localhost` using their published
ports — `http://localhost:8080` for qBittorrent, `http://localhost:9696` for
Prowlarr, and so on — exactly as if they were processes on the same machine,
because from a networking standpoint they are.

### Media directory layout and hardlinks

All of the arr containers, plus Jellyfin, mount the same host directory,
`/srv/media`, at `/data` inside the container. This matters because Sonarr
and Radarr don't copy completed downloads into the library — they hardlink
them, which is instant and uses no extra disk space, but only works when
source and destination are on the same filesystem. Giving every container
the same `/srv/media` mount means a hardlink made inside one container's
filesystem view lands on the same physical files another container sees.

The full flow:

1. Prowlarr pushes indexers to Sonarr and Radarr.
2. Sonarr/Radarr search for wanted content and send grabs to qBittorrent.
3. qBittorrent downloads into `/srv/media/downloads`, through the VPN tunnel.
4. Once a download completes, Sonarr/Radarr hardlink or move the finished
   files into `/srv/media/tv` or `/srv/media/movies`.
5. Jellyfin, mounting those same paths read-only, picks up the new media
   with no extra step.

When configuring the apps in their web UIs, the paths and addresses to use:

- **qBittorrent** (`alpha:8080`): default save path → `/data/downloads`
- **Sonarr** (`alpha:8989`): root folder → `/data/tv`, download client → `localhost:8080`
- **Radarr** (`alpha:7878`): root folder → `/data/movies`, download client → `localhost:8080`
- **Prowlarr** (`alpha:9696`): add indexers here, then add Sonarr (`localhost:8989`) and Radarr (`localhost:7878`) as apps — Prowlarr pushes indexers to both automatically

All inter-service addresses use `localhost` because the containers share a
network namespace.

### Secrets for the VPN

ExpressVPN's manual OpenVPN credentials are stored as a single sops secret,
`expressvpn_credentials` — a two-line file, username on line one, password
on line two (see [`secrets.md`](secrets.md) for how sops-nix decryption
works in general). Gluetun wants these as two separate files, so `arr.nix`
defines a systemd oneshot, `prepare-expressvpn-credentials`, that runs after
`sops-nix.service` and splits the decrypted secret into
`/run/expressvpn/user` and `/run/expressvpn/password` with restrictive
permissions. Gluetun and all four arr containers are ordered to start after
that oneshot, so credentials are always in place before anything tries to
use them.

## Secrets management more broadly

All of alpha's secrets — ExpressVPN credentials, Tailscale auth key, SSH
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

Two separate network boundaries are doing work here, and it's worth being
explicit about which problem each one solves:

- **Tailscale** (`modules/nixos/core/tailscale.nix`) controls who can reach
  alpha at all. No port is opened to the LAN or the public internet; SSH and
  every service's web UI are only reachable from a device on the tailnet.
  This is why the firewall rules in each service module (`allowedTCPPorts`)
  are safe to leave broad — "open" on alpha's firewall still means
  "unreachable from outside the tailnet."
- **Gluetun/ExpressVPN** controls where alpha's own download traffic goes. It
  has nothing to do with inbound access — it's strictly about making sure
  qBittorrent, Sonarr, Radarr, and Prowlarr never make an outbound connection
  that isn't tunneled, with the kill switch guaranteeing a dropped VPN means
  no traffic rather than a silent fallback to a direct connection.

In short: you can only get *to* alpha's services via Tailscale, and alpha's
download stack can only get *out* via the VPN. Neither boundary depends on
the other, which is why the one exception — whitelisting Tailscale's CGNAT
range through Gluetun's kill switch — is scoped as narrowly as possible,
just enough to let tailnet clients reach the arr stack's web UIs without
opening up general egress.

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
