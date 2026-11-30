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
      openFirewall = true;
    };
  };

  system.stateVersion = "26.05";
}
