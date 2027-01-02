# Encrypted ZFS pool on USB data disks: one LUKS container per disk, ZFS on
# top. The disks are deliberately not in disko, so `reimage` can't wipe them;
# `nas-disk` formats them. See docs/beta.md.
{
  config,
  lib,
  pkgs,
  utils,
  username,
  ...
}:
let
  cfg = config.homelab.nas;
  datasets = [
    "personal"
    "photos"
    "media"
    "backups"
  ];

  mounts = map (ds: "srv-tank-${ds}.mount") datasets;

  nas-disk = pkgs.writeShellApplication {
    name = "nas-disk";
    runtimeInputs = [
      config.boot.zfs.package
      pkgs.cryptsetup
      pkgs.gawk
      pkgs.gptfdisk
      pkgs.lvm2 # dmsetup
      pkgs.util-linux
    ];
    runtimeEnv = {
      KEY_FILE = cfg.keyFile;
      OWNER = "${username}:users";
      DISK_UUIDS = lib.concatStringsSep " " (
        lib.mapAttrsToList (name: uuid: "${name}=${uuid}") cfg.disks
      );
    };
    text = builtins.readFile ./nas-disk.sh;
  };

  smartd-alert = pkgs.writeShellScript "smartd-alert" ''
    printf '%s\n' "$SMARTD_MESSAGE" |
      ${lib.getExe config.homelab.alerts.notify} "drive health warning"
  '';
in
{
  imports = [ ../alerts.nix ];

  options.homelab.nas = {
    disks = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      example.disk1 = "0b1c2d3e-0000-0000-0000-000000000000";
      description = "LUKS UUID of each data disk, as printed by nas-disk.";
    };
    keyFile = lib.mkOption {
      type = lib.types.str;
      description = "Path on the node of the key that unlocks every data disk.";
    };
  };

  config = lib.mkMerge [
    {
      environment.systemPackages = [
        nas-disk
        pkgs.cryptsetup # manual recovery
      ];

      boot = {
        supportedFilesystems.zfs = true;
        zfs = {
          forceImportRoot = false;
          devNodes = "/dev/mapper";
        };
        # Cap ZFS's cache at 2 GiB.
        extraModprobeConfig = "options zfs zfs_arc_max=2147483648";
      };

      services.zfs = {
        autoScrub = {
          enable = true;
          interval = "monthly";
        };
        # ZFS's own alerts: instant, but once per event, so
        # homelab.alerts.checks below covers the same problems with reminders.
        # zed.rc is a shell script, which reads the topic when an event happens.
        # Healthy scrubs stay silent.
        zed.settings = {
          ZED_NTFY_TOPIC = "$(cat ${config.sops.secrets."ntfy_topic".path})";
          ZED_NOTIFY_VERBOSE = false;
        };
      };

      # Drive health, if the USB bridge passes it through. `-q never`: keep
      # running when it finds no drive it can read.
      services.smartd = {
        enable = true;
        extraOptions = [ "--quit=never" ];
        notifications.wall.enable = false;
        defaults.autodetected = "-a -m <nomailer> -M daily -M exec ${smartd-alert}";
      };

      # Datasets are mounted by fileSystems below. This unit would only make
      # boot wait for the pool.
      systemd.services.zfs-mount.enable = false;
    }

    # Nothing to unlock or import until `nas-disk init` has run.
    (lib.mkIf (cfg.disks != { }) {
      # Unlocked after boot, not in the initrd; nofail keeps a missing disk
      # from holding up boot.
      environment.etc.crypttab.text = lib.concatStrings (
        lib.mapAttrsToList (name: uuid: ''
          nas-${name} UUID=${uuid} ${cfg.keyFile} luks,nofail,x-systemd.device-timeout=30s
        '') cfg.disks
      );

      # Wait for each disk to unlock or time out, then import. Only the
      # dataset mounts wait for this: NixOS would also order it before
      # zfs-import.target, which holds up boot while a disk is missing.
      systemd.services.zfs-import-tank = rec {
        requiredBy = lib.mkForce mounts;
        before = lib.mkForce (mounts ++ [ "shutdown.target" ]);
        wants = map (name: "systemd-cryptsetup@${utils.escapeSystemdPath "nas-${name}"}.service") (
          lib.attrNames cfg.disks
        );
        after = wants;
      };

      # The reason ZFS gives, then each device that's offline or has errors.
      # No error counts: they'd make every change a new alert.
      homelab.alerts.checks = ''
        if pool=$(timeout 30 ${config.boot.zfs.package}/bin/zpool status -x tank 2>&1); then
          awk '
            /^ *state:/ { if ($2 != "ONLINE") print "Array tank is " $2 }
            /^status:/ { reason = 1; sub(/^status: */, "") }
            /^(action|  *scan|config):/ { reason = 0 }
            reason { sub(/^[ \t]+/, ""); print }
            /^config:/ { config = 1 }
            /^errors:/ { config = 0; if (!/No known data errors/) print "Some files are damaged" }
            config && $1 ~ /^nas-|^[0-9]+$/ && ($2 != "ONLINE" || $3 $4 $5 != "000") {
              print "Drive " $1 ": " ($2 == "ONLINE" ? "has errors" : $2)
            }
          ' <<< "$pool"
        else
          echo "Array tank is not available"
        fi
      '';

      fileSystems = lib.listToAttrs (
        map (
          ds:
          lib.nameValuePair "/srv/tank/${ds}" {
            device = "tank/${ds}";
            fsType = "zfs";
            options = [ "nofail" ];
          }
        ) datasets
      );

      services.sanoid = {
        enable = true;
        templates = {
          precious = {
            hourly = 24;
            daily = 30;
            monthly = 6;
            autosnap = true;
            autoprune = true;
          };
          daily = {
            hourly = 0;
            monthly = 0;
            autosnap = true;
            autoprune = true;
          };
        };
        datasets = {
          "tank/personal".useTemplate = [ "precious" ];
          "tank/photos".useTemplate = [ "precious" ];
          "tank/backups" = {
            useTemplate = [ "daily" ];
            daily = 14;
          };
          "tank/media" = {
            useTemplate = [ "daily" ];
            daily = 3;
          };
        };
      };
    })
  ];
}
