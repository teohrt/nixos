{ pkgs, ... }:
{
  environment.systemPackages = [
    pkgs.libheif
    pkgs.libheif.out
  ];
  environment.pathsToLink = [ "share/thumbnailers" ];

  programs.thunar = {
    enable = true;
    plugins = [
      pkgs.thunar-volman
      pkgs.thunar-archive-plugin
    ];
  };
  services = {
    gvfs.enable = true;
    udisks2.enable = true;
    tumbler.enable = true;
  };
}
