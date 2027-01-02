# beta, the NAS

How `beta` stores and shares files, and what to do when a drive fails.
Installing it is in [Adding a homelab node](adding-a-homelab-node.md); the
reasons behind the design are in [Decisions](decisions.md).

beta is a libvirt VM today, with emulated USB disks. On bare metal its data
drives will sit in a TerraMaster D4-320, a USB enclosure without RAID of its
own.

## Storage

```
USB drive ── partition ── LUKS (nas-disk2) ──┐
                                             ├── ZFS mirror: pool "tank"
USB drive ── partition ── LUKS (nas-disk3) ──┘
```

Either drive can fail without losing data. A mirror isn't a backup: deletions
and corruption by a program reach both drives.

| Folder | For | Workstations | alpha |
|--------|-----|--------------|-------|
| `/srv/tank/personal` | personal files | read-write | no access |
| `/srv/tank/media` | movies, TV, torrents, ROMs | read-write | read-write |
| `/srv/tank/photos` | Immich's photos and videos | read-only | read-write |
| `/srv/tank/backups` | [alpha's backups](backups.md) | no access | no access |

- **Only those four folders are on the array.** `/srv/tank` itself is a
  folder on the OS disk, so anything put directly in it is neither mirrored
  nor safe from `reimage`.
- **Torrents and the media library both belong in `media`.** Hardlinks don't
  work between datasets.
- **The data drives aren't in the disko config**, so `reimage` leaves them
  alone. `homelab.nas.disks` in `hosts/homelab/beta/default.nix` lists their
  LUKS UUIDs, which is all NixOS needs to unlock and mount them.
- **Unlocking is automatic** once the OS disk is unlocked at the console. The
  key is `beta_array_key` in `secrets/homelab.yaml`. Each drive also has a
  recovery passphrase, kept in 1Password.

Layout, snapshot retention, scrubs and the ZFS memory cap are set in
`modules/nixos/homelab/nas/storage.nix`.

### Snapshots

Deleted or overwritten files can be copied back from a snapshot, on beta:

```bash
ls /srv/tank/personal/.zfs/snapshot/
cp /srv/tank/personal/.zfs/snapshot/<snapshot>/<file> /srv/tank/personal/
```

A deleted file's space is only freed once the last snapshot holding it
expires.

## Sharing

The folders are shared over NFS, on the tailnet only, to the machines named in
`modules/nixos/homelab/nas/sharing.nix`. Mounts connect on first access:

- workstations: `/mnt/beta_data`, everything but `backups`
  (`modules/nixos/workstation/mount-beta-data.nix`);
- alpha: `media` at `/srv/data` and `photos` at `/mnt/beta_photos`, for its apps
  (`modules/nixos/homelab/mount-beta-data.nix`).

Add photos through Immich, not by copying files into `photos`: it only shows
what's in its database.

To share with another machine, add its tailnet name in `sharing.nix`. Files
written from any client belong to `trace`.

**Disable key expiry** for beta in the
[Tailscale admin console](https://login.tailscale.com/admin/machines), again
after each reimage. Otherwise SSH and the shares stop when the login expires.

## Alerts

beta sends phone notifications through [ntfy.sh](https://ntfy.sh). To get them,
install the ntfy app and subscribe to the topic printed by:

```bash
sops -d --extract '["ntfy_topic"]' secrets/homelab.yaml
```

Anyone who knows the topic can read the alerts and send fake ones, so treat it
like a password. To change it, edit the secret, deploy and subscribe again.

- **Array problems and failed services** are checked every 5 minutes
  (`modules/nixos/homelab/alerts.nix`). You get one alert when something goes
  wrong or changes, a reminder each day it lasts, and an "all clear".
- **ZFS's own alerts** arrive as soon as a drive drops out, or when a scrub or
  resilver finishes with problems. They're sent once per event, so a failed
  drive usually means one of these and one from the check above.
- **Failing drive health** (SMART) comes from `smartd`, if the enclosure passes
  the data through. `systemctl status smartd` shows how many drives it reads.

beta can't tell you when it's off, offline, or waiting for its passphrase, but
alpha does: it alerts when it can't open beta's folders.

To send a test: `echo hello | sudo homelab-notify test`. To silence alerts while
working on the drives: `sudo systemctl stop homelab-alerts.timer zfs-zed`, then
`start` them again (a reboot also does).

After a drive had errors, the alert stays until `sudo zpool clear tank`. Run
`sudo zpool scrub tank` afterwards to check they don't come back.

## Working on the drives

`nas-disk` (`modules/nixos/homelab/nas/nas-disk.sh`) does every step that
changes a drive. It only formats blank drives, and asks for the drive's serial
first. Use the whole drive's `/dev/disk/by-id/` path, not `/dev/sdX`, which
changes between boots.

In `zpool status`, `ONLINE` with "No known data errors" is healthy; `DEGRADED`
means running on one drive.

### First drive

```bash
sudo nas-disk init /dev/disk/by-id/<drive>
```

Add the printed `diskN` line to `homelab.nas.disks`, then `deploy .#beta`.

### Add the mirror

```bash
sudo nas-disk attach /dev/disk/by-id/<drive>
```

The new drive must be at least as big as the first. Add its line and deploy
**before rebooting**, or it won't be unlocked. The data has one copy until
`zpool status` says the resilver is done.

`nas-disk` refuses a third drive: adding a second pair isn't supported yet.

### A drive or the enclosure disconnected

Reconnect it, then, for each drive that dropped out:

```bash
sudo nas-disk reopen <diskN>
zpool status
sudo zpool scrub tank
```

If every drive was gone, the array is `SUSPENDED`: programs using it hang, and
carry on after `reopen`. Check any file that was being saved at the time.

### Replace a dead drive

With the new drive connected (`zpool status` shows which `diskN` is gone):

```bash
sudo nas-disk replace <diskN> /dev/disk/by-id/<new drive>
```

When the resilver is done, swap the old line in `homelab.nas.disks` for the
printed one and deploy.

### Starting with a drive missing

SSH comes up as usual, but the array takes about 3½ minutes: beta waits for
the drive before going on without it.

### Opening the drives on another machine

Any Linux with ZFS support will do. For each drive, unlock it with its
recovery passphrase, then import the pool read-only:

```bash
sudo cryptsetup open /dev/disk/by-uuid/<luks-uuid> nas-<diskN>
sudo zpool import -f -N -o readonly=on -d /dev/mapper tank
sudo mount --mkdir -t zfs -o ro tank/personal /mnt/personal
```

One drive of the mirror is enough.
