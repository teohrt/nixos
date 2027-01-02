# alpha's big files live on beta: media, torrents and ROMs at /srv/data, and
# Immich's originals at /mnt/beta_photos (./nas/sharing.nix). Databases and app
# state stay on alpha; databases don't belong on network shares.
{
  lib,
  pkgs,
  utils,
  ...
}:
let
  # Mounted on first access, so beta being offline doesn't hold up boot. No
  # softerr, unlike on workstations: apps write here, so when beta goes away
  # they should wait for it, not lose data.
  mount = dataset: {
    device = "beta:/srv/tank/${dataset}";
    fsType = "nfs";
    options = [
      "nfsvers=4.2"
      "noauto"
      "x-systemd.automount"
      "x-systemd.mount-timeout=10s"
      "_netdev"
      "noatime"
    ];
  };

  # Fails unless the folder is beta's, so that nothing lands on alpha's disk.
  # Opening the folder is what mounts it.
  require-beta = pkgs.writeShellApplication {
    name = "require-beta";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      if ! timeout 60 ls "$1" > /dev/null 2>&1 ||
        [[ $(timeout 10 stat -f -c %T "$1") != nfs ]]; then
        echo "$1 isn't available from beta" >&2
        exit 1
      fi
      if [[ $1 == /srv/data ]]; then
        mkdir -p /srv/data/{media,torrents}/{movies,tv} /srv/data/roms
      fi
    '';
  };

  needs = {
    immich-server = "/mnt/beta_photos";
    # File Browser and xyOps can open all of /srv/data.
    filebrowser = "/srv/data";
    jellyfin = "/srv/data";
    qbittorrent = "/srv/data";
    radarr = "/srv/data";
    romm = "/srv/data";
    sonarr = "/srv/data";
    xyops = "/srv/data";
  };
in
{
  imports = [ ./alerts.nix ];

  fileSystems = {
    "/srv/data" = mount "media";
    "/mnt/beta_photos" = mount "photos";
  };

  # Keep trying until beta is there: after a power cut it may still be waiting
  # for its passphrase.
  systemd.services = lib.mapAttrs' (
    name: dir:
    let
      automount = [ "${utils.escapeSystemdPath dir}.automount" ];
    in
    lib.nameValuePair "docker-${name}" {
      wants = automount;
      after = automount;
      startLimitIntervalSec = 0;
      serviceConfig = {
        ExecStartPre = lib.mkBefore [ "${lib.getExe require-beta} ${dir}" ];
        RestartSec = "30s";
      };
    }
  ) needs;

  homelab.alerts.checks = lib.concatMapStrings (dir: ''
    ${lib.getExe require-beta} ${dir} 2>&1 || true
  '') (lib.unique (lib.attrValues needs));
}
