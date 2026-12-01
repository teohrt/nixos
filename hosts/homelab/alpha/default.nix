{
  pkgs,
  pkgs-unstable,
  lib,
  config,
  username,
  ...
}:
{
  imports = [
    ./hardware.nix
  ];

  networking.hostName = "alpha";

  disko.devices.disk.main.device = "/dev/vda";

  users.users.root.openssh.authorizedKeys.keys =
    config.users.users.${username}.openssh.authorizedKeys.keys;
  services = {
    openssh.settings.PermitRootLogin = lib.mkForce "prohibit-password";
    xserver = {
      enable = true;
      desktopManager.lxqt.enable = true;
    };
    displayManager.autoLogin = {
      enable = true;
      user = "trace";
    };
    jellyfin = {
      enable = true;
      openFirewall = true; # default port 8096
    };
    immich = {
      enable = true;
      host = "0.0.0.0";
      openFirewall = true; # default port 2283
      package = pkgs-unstable.immich;
    };
  };

  system.stateVersion = "26.05";
}
