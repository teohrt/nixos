{ pkgs, ... }:
{
  imports = [
    ./hardware.nix
  ];

  networking.hostName = "alpha";

  disko.devices.disk.main.device = "/dev/vda";

  services.xserver = {
    enable = true;
    desktopManager.lxqt.enable = true;
  };

  services.displayManager.autoLogin = {
    enable = true;
    user = "trace";
  };

  system.stateVersion = "26.05";
}
