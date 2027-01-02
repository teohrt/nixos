_: {
  imports = [
    ./hardware.nix
    ../../../modules/nixos/homelab/backup.nix
    ../../../modules/nixos/homelab/mount-beta-data.nix
    ../../../modules/nixos/homelab/services/jellyfin.nix
    ../../../modules/nixos/homelab/services/immich.nix
    ../../../modules/nixos/homelab/services/romm.nix
    ../../../modules/nixos/homelab/services/homepage
    ../../../modules/nixos/homelab/services/arr.nix
    ../../../modules/nixos/homelab/services/portainer.nix
    ../../../modules/nixos/homelab/services/filebrowser.nix
    ../../../modules/nixos/homelab/services/authentik.nix
    ../../../modules/nixos/homelab/services/xyops.nix
  ];

  networking.hostName = "alpha";

  disko.devices.disk.main.device = "/dev/vda";

  system.stateVersion = "26.05";
}
