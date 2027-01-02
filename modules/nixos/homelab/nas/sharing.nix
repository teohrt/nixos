# NFS shares of the pool, for tailnet machines only: the firewall trusts
# tailscale0 and nothing here opens a port elsewhere. NFS believes the client,
# so root on a listed machine gets everything that machine is allowed.
{
  config,
  lib,
  pkgs,
  username,
  ...
}:
let
  workstations = [
    "framework-16"
    "my-thinkpad"
  ];

  # Every client user acts as the main user, so ownership is the same
  # everywhere. `mountpoint`: never export the bare folder on the OS disk when
  # the dataset isn't mounted.
  options = lib.concatStringsSep "," [
    "all_squash"
    "anonuid=${toString config.users.users.${username}.uid}"
    "anongid=${toString config.users.groups.users.gid}"
    "no_subtree_check"
    "mountpoint"
  ];

  export =
    dataset: access: hosts:
    "/srv/tank/${dataset} ${lib.concatMapStringsSep " " (host: "${host}(${access},${options})") hosts}";
in
{
  # The exports need it at build time; 1000 is what NixOS assigned anyway.
  users.users.${username}.uid = 1000;

  services.nfs = {
    server = {
      enable = true;
      exports = lib.concatLines [
        (export "personal" "rw" workstations)
        # alpha gets media and photos, which its apps store here, and nothing
        # else.
        (export "media" "rw" (workstations ++ [ "alpha" ]))
        (export "photos" "rw" [ "alpha" ])
        # Read-only: Immich tracks these files, so changes go through it.
        (export "photos" "ro" workstations)
        # Read-only: a compromised workstation shouldn't reach the backups.
        (export "backups" "ro" workstations)
      ];
    };
    settings.nfsd = {
      vers3 = false;
      vers4 = true;
    };
  };

  # Exports to names that don't resolve are skipped: MagicDNS isn't up yet when
  # NFS starts at boot, and a reinstalled machine gets a new address. So apply
  # them again regularly. A machine that's missing only logs a warning.
  systemd.services.nfs-export-tailnet = {
    description = "Re-export NFS shares to tailnet names";
    after = [ "nfs-server.service" ];
    requisite = [ "nfs-server.service" ];
    serviceConfig.Type = "oneshot";
    script = "${pkgs.nfs-utils}/bin/exportfs -ra || true";
  };
  systemd.timers.nfs-export-tailnet = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnActiveSec = "30s";
      OnUnitActiveSec = "2min";
    };
  };
}
