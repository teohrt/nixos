# Backups

Every night at 02:30 alpha backs up `/srv` to beta with
[restic](https://restic.net), encrypted
(`modules/nixos/homelab/backup.nix`). beta stores the backups in
`/srv/tank/backups` and deletes old ones
(`modules/nixos/homelab/nas/backup-server.nix`).

**This is the only copy besides alpha itself, and it's in the same house.**
There's no offsite copy.

**Immich's photos aren't backed up at all.** They're stored on beta, where the
mirror covers a dead drive and [snapshots](beta.md#snapshots) cover deletions
for up to 6 months, but losing beta loses them. The same goes for `personal`.
Keep another copy of anything irreplaceable.

## What's included

Everything in `/srv`, except:

- media, torrents, ROMs and Immich's photos, which are on beta already;
- caches;
- live database files. Copying those can give a broken copy, so the databases
  are exported to `/var/lib/homelab-backup` first and that is backed up.
  Portainer's is the exception: it's copied as is, because Nix sets Portainer up
  again anyway.

SQLite databases are found automatically. **A new service with its own Postgres
or MariaDB needs adding to `backup.nix`**: export it, exclude its data folder,
and load it in `restore-srv`.

beta keeps 7 daily, 5 weekly and 12 monthly backups. It prunes and checks them
on Sundays. Only the newest backup of each day survives that.

alpha can add backups but not delete them, so someone who takes over alpha can't
destroy the old ones.

## Checking

On alpha, `restic-srv` is restic with the repository and passwords filled in:

```bash
sudo restic-srv snapshots
sudo systemctl start restic-backups-srv   # back up now
```

A failed backup is retried every 15 minutes, up to 4 attempts, then sends an
[alert](beta.md#alerts).

## Restoring

### Everything

On alpha, after a [reimage](adding-a-homelab-node.md) if it was wiped. Let all
the containers start once first, so their images are downloaded.

```bash
sudo restore-srv                 # lists the backups
sudo restore-srv <snapshot id>
```

After a reimage, **don't pick the newest without looking**: if 02:30 has passed,
it's a backup of the empty apps. Its date and size give it away.

The command stops the apps, moves the current `/srv` to `/srv.before-restore`,
restores the files and databases, and starts the apps again. Folders on
beta aren't touched. Check the apps, then delete `/srv.before-restore`.

### A few files

```bash
sudo restic-srv restore <snapshot id> --target /tmp/restored --include /srv/romm/assets
```

### Without alpha

The repository is a folder on beta, so any machine with restic can read it. The
password is `restic_repo_password` in `secrets/homelab.yaml`:

```bash
ssh root@beta
RESTIC_PASSWORD_FILE=/run/secrets/restic_repo_password \
  nix run nixpkgs#restic -- -r /srv/tank/backups/restic/alpha snapshots
```
