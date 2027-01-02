# Receives alpha's backups (../backup.nix) in tank/backups. Append-only: alpha
# can add backups but not delete them, so old ones are pruned here. Reachable
# on the tailnet only; the firewall trusts nothing but tailscale0.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  dir = "/srv/tank/backups/restic";
  secret = {
    sopsFile = ../../../../secrets/homelab.yaml;
    owner = "restic";
  };
in
{
  imports = [ ../alerts.nix ];

  sops.secrets = {
    "restic_htpasswd" = secret;
    "restic_repo_password" = secret;
  };

  services.restic.server = {
    enable = true;
    dataDir = dir;
    appendOnly = true;
    htpasswd-file = config.sops.secrets."restic_htpasswd".path;
    # Each user gets only the repository named after it. The module's own
    # option would also create a file in dataDir before the array is mounted.
    extraFlags = [ "--private-repos" ];
  };

  # Never create the folder on the OS disk while the array isn't mounted.
  users.users.restic = {
    home = lib.mkForce "/var/empty";
    createHome = lib.mkForce false;
  };

  systemd = {
    services = {
      restic-rest-server = {
        # Started by its socket, so that boot doesn't wait for the array.
        wantedBy = lib.mkForce [ ];
        requires = [ "restic-dir.service" ];
        after = [ "restic-dir.service" ];
      };
      # Its own unit: the server's sandbox needs the folder to exist already.
      restic-dir = {
        description = "Create the backup folder on the array";
        unitConfig.RequiresMountsFor = [ "/srv/tank/backups" ];
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${pkgs.coreutils}/bin/install -d -o restic -g restic -m 0700 ${dir}";
        };
      };

      restic-prune = {
        description = "Prune and check alpha's backups";
        unitConfig.RequiresMountsFor = [ "/srv/tank/backups" ];
        environment = {
          RESTIC_REPOSITORY = "${dir}/alpha";
          RESTIC_PASSWORD_FILE = config.sops.secrets."restic_repo_password".path;
          RESTIC_CACHE_DIR = "%C/restic-prune";
        };
        # Keep by age, not count, so a hacked alpha can't push out the real
        # backups by adding many fake ones.
        script = ''
          restic() { ${lib.getExe pkgs.restic} --retry-lock 1h "$@"; }
          restic forget --prune --group-by "" \
            --keep-within-daily 7d --keep-within-weekly 35d --keep-within-monthly 1y
          restic check
        '';
        serviceConfig = {
          Type = "oneshot";
          User = "restic";
          CacheDirectory = "restic-prune";
          UMask = "0077";
        };
      };
    };
    timers.restic-prune = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = "Sun 05:00";
        Persistent = true;
      };
    };
  };
}
