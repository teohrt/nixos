{ config, ... }:
{
  imports = [
    ./hardware.nix
    ../../../modules/nixos/homelab/nas/backup-server.nix
    ../../../modules/nixos/homelab/nas/sharing.nix
    ../../../modules/nixos/homelab/nas/storage.nix
  ];

  networking = {
    hostName = "beta";
    # ZFS ties the pool to this ID. Never change it.
    hostId = "be7a0001";
  };

  # The OS disk, wiped by `reimage`. On bare metal use a /dev/disk/by-id/
  # path: a USB data disk could come up as /dev/sda.
  disko.devices.disk.main.device = "/dev/vda";

  sops.secrets."beta_array_key".sopsFile = ../../../secrets/homelab.yaml;

  homelab.nas = {
    keyFile = config.sops.secrets."beta_array_key".path;
    # Printed by `nas-disk init` and `nas-disk attach`.
    disks = {
      disk2 = "2a00b916-8c3f-45b4-8806-919cfd387169";
      disk3 = "434275e4-58b4-4aac-b6f3-6b2bddab7503";
    };
  };

  system.stateVersion = "26.11";
}
