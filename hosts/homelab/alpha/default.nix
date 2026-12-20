{
  pkgs,
  lib,
  config,
  username,
  ...
}:
{
  imports = [
    ./hardware.nix
    ../../../modules/nixos/optional/jellyfin.nix
    ../../../modules/nixos/optional/immich.nix
    ../../../modules/nixos/optional/romm.nix
    ../../../modules/nixos/optional/homepage.nix
    ../../../modules/nixos/optional/arr.nix
    ../../../modules/nixos/optional/portainer.nix
    ../../../modules/nixos/optional/filebrowser.nix
    ../../../modules/nixos/optional/authentik.nix
    ../../../modules/nixos/optional/xyops.nix
  ];

  networking.hostName = "alpha";

  disko.devices.disk.main.device = "/dev/vda";

  users.users.root.openssh.authorizedKeys.keys =
    config.users.users.${username}.openssh.authorizedKeys.keys;
  services = {
    openssh.settings.PermitRootLogin = lib.mkForce "prohibit-password";
  };

  system.stateVersion = "26.05";
}
