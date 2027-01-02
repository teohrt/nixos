# Nightly backup of alpha's /srv to beta (nas/backup-server.nix). Restoring is
# in docs/backups.md.
#
# Copying a live database's files can give a broken copy, so databases are
# exported to `staging` first and their live files left out.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  staging = "/var/lib/homelab-backup";
  secret.sopsFile = ../../../secrets/homelab.yaml;

  export-databases = pkgs.writeShellApplication {
    name = "export-databases";
    runtimeInputs = [
      config.virtualisation.docker.package
      pkgs.coreutils
      pkgs.findutils
      pkgs.gnused
      pkgs.sqlite
    ];
    text = ''
      umask 077
      rm -rf ${staging}
      mkdir -p ${staging}/sql

      docker exec authentik-postgres pg_dump -U authentik --clean --if-exists authentik \
        > ${staging}/sql/authentik.sql
      docker exec immich-postgres pg_dump -U immich --clean --if-exists immich \
        > ${staging}/sql/immich.sql
      # shellcheck disable=SC2016 # expands in the container
      docker exec romm-db sh -c \
        'MYSQL_PWD=$MARIADB_ROOT_PASSWORD mariadb-dump -u root --single-transaction romm' \
        > ${staging}/sql/romm.sql

      # Every SQLite database, recognised by its header, to the same path under
      # ${staging}. The live files go on the exclude list.
      : > ${staging}/exclude
      find /srv -xdev -path /srv/data -prune -o \
        -type f -size +0 ! -name '*-wal' ! -name '*-shm' -print0 |
        while IFS= read -r -d "" db; do
          [[ $(head -c 15 "$db" | tr -d '\0') == "SQLite format 3" ]] || continue
          copy=${staging}$db
          mkdir -p "$(dirname "$copy")"
          sqlite3 -cmd ".timeout 30000" "$db" ".backup '$copy'"
          chown --reference="$db" "$copy"
          chmod --reference="$db" "$copy"
          for suffix in "" -wal -shm -journal; do
            printf '%s\n' "$db$suffix"
          done | sed 's/[][*?\\]/\\&/g; s/\$/$$/g' >> ${staging}/exclude
        done
    '';
  };

  restore-srv = pkgs.writeShellApplication {
    name = "restore-srv";
    excludeShellChecks = [ "SC2016" ]; # expands in the container
    runtimeInputs = [
      config.virtualisation.docker.package
      pkgs.coreutils
      pkgs.findutils
    ];
    runtimeEnv.CONTAINERS = map (name: "docker-${name}.service") (
      lib.attrNames config.virtualisation.oci-containers.containers
    );
    text = ''
      if [[ $# -ne 1 ]]; then
        echo "usage: restore-srv <snapshot id>"
        restic-srv snapshots --compact
        exit 1
      fi
      old=/srv.before-restore
      [[ ! -e $old ]] || { echo "$old exists; move or delete it first" >&2; exit 1; }
      restic-srv cat snapshot "$1" > /dev/null

      echo "Replaces everything in /srv with backup $1. Current data is moved to $old,"
      echo "except /srv/data, which is on beta and isn't touched."
      read -rp "Type 'restore' to go ahead: " answer
      [[ $answer == restore ]] || exit 1

      # The service too: a retry would delete ${staging} during the restore.
      systemctl stop restic-backups-srv.{timer,service} "''${CONTAINERS[@]}"

      mkdir -m 0700 "$old"
      find /srv -mindepth 1 -maxdepth 1 ! -name data -exec mv -t "$old" {} +
      rm -rf ${staging}
      restic-srv restore "$1" --target / --exclude /srv/data
      # Files only: the folders under staging have the wrong owners and modes.
      (cd ${staging}/srv && find . -type f -exec cp -a {} /srv/{} \;)
      # Folders that aren't in the backup, such as caches.
      systemd-tmpfiles --create

      echo "Loading the databases..."
      systemctl start docker-{authentik-postgres,immich-postgres,romm-db}.service
      # Over TCP: while it initialises, a database only answers on its socket.
      wait_for() { timeout 180 sh -c 'until "$@" > /dev/null 2>&1; do sleep 2; done' _ "$@"; }
      for db in authentik immich; do
        wait_for docker exec "$db-postgres" pg_isready -h 127.0.0.1 -U "$db"
        docker exec -i "$db-postgres" \
          psql -q -o /dev/null -v ON_ERROR_STOP=1 --single-transaction -U "$db" -d "$db" < ${staging}/sql/"$db".sql
      done
      wait_for docker exec romm-db sh -c 'MYSQL_PWD=$MARIADB_ROOT_PASSWORD mariadb-admin -h 127.0.0.1 -u root status'
      docker exec -i romm-db sh -c 'MYSQL_PWD=$MARIADB_ROOT_PASSWORD mariadb -u root romm' < ${staging}/sql/romm.sql

      systemctl start "''${CONTAINERS[@]}" restic-backups-srv.timer
      echo "Done. Check the apps, then delete $old."
    '';
  };
in
{
  imports = [ ./alerts.nix ];

  environment.systemPackages = [ restore-srv ];

  sops = {
    secrets = {
      "restic_rest_password" = secret;
      "restic_repo_password" = secret;
    };
    templates."restic.env".content = ''
      RESTIC_REST_USERNAME=alpha
      RESTIC_REST_PASSWORD=${config.sops.placeholder."restic_rest_password"}
    '';
  };

  # Also installs `restic-srv`: restic with the repository and passwords set.
  services.restic.backups.srv = {
    repository = "rest:http://beta:8000/alpha/";
    passwordFile = config.sops.secrets."restic_repo_password".path;
    environmentFile = config.sops.templates."restic.env".path;
    initialize = true;
    backupPrepareCommand = lib.getExe export-databases;
    paths = [
      "/srv"
      staging
    ];
    exclude = [
      # Exported above.
      "/srv/authentik/postgres"
      "/srv/immich/postgres"
      "/srv/romm/db"
      # On beta already (mount-beta-data.nix), like Immich's originals.
      "/srv/data"
      # Can be downloaded again. Immich's thumbnails could be generated again
      # too, but that takes hours on a big library.
      "/srv/immich/cache"
      "/srv/jellyfin/cache"
    ];
    extraBackupArgs = [
      "--exclude-file=${staging}/exclude"
      "--retry-lock=1h"
    ];
    timerConfig = {
      OnCalendar = "02:30";
      Persistent = true;
    };
  };

  # Retry before alerting: after a boot the containers may still be starting,
  # or beta may be waiting for its passphrase.
  systemd.services.restic-backups-srv = {
    startLimitIntervalSec = 7200;
    startLimitBurst = 4;
    serviceConfig = {
      Restart = "on-failure";
      RestartSec = "15min";
    };
  };
}
