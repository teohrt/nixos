# Decisions

Why things are the way they are. One entry per decision; when one changes,
rewrite its entry rather than adding a contradicting one.

## Tailnet-only, plain HTTP

**Decision.** alpha's services are reachable only over Tailscale, as
`http://alpha:<port>`. Nothing is exposed to the LAN or the internet, and
this stays true after the move to bare metal on the home LAN.

**Why.** WireGuard already encrypts and authenticates every connection, so
one perimeter covers every app with no domain or certificates to manage.

**Consequences.** Devices that want the services (TVs included) need
Tailscale. Leaving the tailnet would send Authentik's password and cookies in
the clear; the fix then is a domain, a wildcard certificate and one subdomain
per app on 443 (`enableACME`/`forceSSL` per vhost), which would also let apps
publish on their own ports again. Until then, browser features that need a
secure context don't work (RomM's PSP core).

## Publish addresses, not the firewall

**Decision.** Containers publish only on `127.0.0.1` (or the docker bridge
where another container needs them). nginx listens on `0.0.0.0`, admitted by
the firewall only on `tailscale0`, and apps publish on their port plus 10000.

**Why.** Docker DNATs published ports through FORWARD, so
`networking.firewall.allowedTCPPorts` never sees them, and a bare
`"PORT:PORT"` is open on every interface. nginx is a host process, so the
firewall does apply to it, and this needs no tailnet IP in the config, so a
reimage or new IP changes nothing. The +10000 offset exists because Linux
won't let nginx bind `0.0.0.0:<port>` while Docker holds `127.0.0.1:<port>`.

**Consequences.** No `allowedTCPPorts` for services (the only rule is
`docker0` :9090, for Portainer). Getting a publish address wrong exposes the
app; review those, not the firewall.

## Containers, not native NixOS modules

**Decision.** Services run as `virtualisation.oci-containers`, not
`services.jellyfin` and friends. nginx is the exception.

**Why.** Upstream images are what each project documents, they move between
hosts unchanged, and debugging is the same everywhere (`docker logs`,
`docker exec`). nginx is infrastructure: config checked at build time, reload
on change, ACME available later.

**Consequences.** NixOS manages the runtime and container config, not the
app's own settings, which is why some apps need
[first-run setup](alpha-setup.md) or an API-driven unit (`portainer-settings`,
`xyops-sync`).

## The arr stack is one trust zone

**Decision.** Containers on the `arr` network skip each other's logins
(`DisabledForLocalAddresses`, qBittorrent's subnet whitelist). The boundary is
the network: nothing else joins it, and its UIs are loopback-only behind
Authentik. All but Gluetun drop `NET_RAW`.

**Why.** qBittorrent talks to torrent peers and FlareSolverr loads arbitrary
pages; compromise of one is assumed to take the rest anyway, so logins
between them add friction without protection.

**Consequences.** Nothing else may be attached to `arr`.

## Secrets split by role, one homelab key

**Decision.** sops files are split by who may read them; homelab nodes share
one age key, which can't open `workstation.yaml`. There's no offline admin
key: all private keys are backed up in 1Password.

**Why.** A compromised node shouldn't be able to SSH into the workstations or
read GitHub keys. One shared node key means a new node needs no `.sops.yaml`
change.

**Consequences.** Secrets are edited on workstations only. Losing 1Password
and both workstations loses the secrets. Details in [Secrets](secrets.md).

## Stable SSH host keys across reimages

**Decision.** Each node's SSH host key is stored in `secrets/homelab.yaml`
and restored by `reimage`.

**Why.** Workstations pin alpha's key (SSHFS, `known_hosts`); a reinstall
shouldn't break them.

**Consequences.** A new node's first `reimage` generates and stores a key,
which has to be committed and pinned.
