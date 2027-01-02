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

## beta: ZFS mirrors on LUKS

**Decision.** beta's array is ZFS, mirrored in pairs, on one LUKS container
per drive. It runs the default NixOS kernel.

**Why.** ZFS mounts and serves a mirror with a dead drive, and turns a single
drive into a mirror with one command. btrfs, which also repairs bad blocks from
the good copy, needs manual steps for both. Mirrors allow starting with
one drive, and rebuilding reads only the partner. LUKS hides everything about
the pool and gives each drive a second, recovery passphrase.

**Consequences.** ZFS is outside the kernel tree, so beta can't use kernels it
doesn't support yet; the build fails if it tries. Mirrors give half the raw
space, and can't be converted to RAIDZ in place. After a USB dropout LUKS has
to be reconnected before ZFS can use the drive, which is what
`nas-disk reopen` does ([Working on the drives](beta.md#working-on-the-drives)).

## beta's data drives are outside disko

**Decision.** Only the OS disk is in the disko config. `nas-disk` formats the
data drives, and the config refers to them by LUKS UUID.

**Why.** `reimage` erases every disk disko knows about.

**Consequences.** Creating the array and adding drives are commands, not
config. The config declares everything after that: unlocking, mounts,
snapshots, scrubs and shares.

## NFS over the tailnet for beta

**Decision.** beta shares its folders over NFSv4, to named tailnet machines
only. alpha gets `media` and `photos`, where its apps keep their big files, and
nothing else.

**Why.** All clients run Linux, and NFS is faster than SSHFS and supports the
hardlinks the arr apps need. Tailscale supplies the encryption and proves
which machine is asking, which NFS alone doesn't.

**Consequences.** There's no login: any program on an allowed machine has that
machine's access: a compromised alpha could delete photos, leaving beta's
snapshots to restore from. Sharing depends on Tailscale, as SSH already did, and
alpha's media apps and Immich depend on beta. Databases stay on alpha, because
they don't belong on network shares.

## ntfy.sh for alerts

**Decision.** Alerts go through the public ntfy.sh server. They come from
ZFS's event daemon and from a check that runs every 5 minutes.

**Why.** A monitoring stack is too much for a few alerts, and a self-hosted ntfy
could go down with the machine it reports on. ZFS's own alerts are instant but fire once
per event; the check adds reminders, failed services, and a drive that was
already gone at boot.

**Consequences.** The topic name is the only protection, so it's in sops, and
ntfy.sh can read the messages. Most drive problems are reported twice. An offline beta can't report itself.

## restic to beta for alpha's backups

**Decision.** alpha pushes `/srv` to an append-only restic server on beta, as
NixOS services rather than containers. beta deletes old backups.

**Why.** Append-only means a compromised alpha can't destroy its backups, which
an NFS share would allow. The job needs root on `/srv` and access to Docker, so
a container would add a layer without isolating anything, and restoring
shouldn't depend on Docker's state.

**Consequences.** restic follows nixpkgs instead of a pinned image. Databases
need an explicit export. beta holds the repository password so it can prune, so
someone who takes over beta can read and delete the backups.
