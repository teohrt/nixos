{ pkgs-unstable, ... }:
{
  services.immich = {
    enable = true;
    host = "0.0.0.0";
    openFirewall = true; # 2283
    package = pkgs-unstable.immich;
  };
}
