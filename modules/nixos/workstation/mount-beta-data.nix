# beta's NAS folders at /mnt/beta_data (personal, media, photos, backups). Who may
# write where is set in modules/nixos/homelab/nas/sharing.nix.
_: {
  # Mounted on first access, like mount-alpha-data.nix, so beta being offline
  # never fails a unit. softerr: when beta goes away, programs get an error
  # instead of hanging until it returns.
  fileSystems."/mnt/beta_data" = {
    device = "beta:/srv/tank";
    fsType = "nfs";
    options = [
      "nfsvers=4.2"
      "noauto"
      "x-systemd.automount"
      "x-systemd.mount-timeout=10s"
      "_netdev"
      "noatime"
      "softerr"
      "timeo=100"
      "retrans=2"
    ];
  };
}
