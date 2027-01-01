# beta's media folder at /mnt/beta_media, the only one alpha may open
# (./nas/sharing.nix).
_: {
  # Mounted on first access, so beta being offline never fails a unit.
  # softerr: when beta goes away, programs get an error instead of hanging.
  fileSystems."/mnt/beta_media" = {
    device = "beta:/srv/tank/media";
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
