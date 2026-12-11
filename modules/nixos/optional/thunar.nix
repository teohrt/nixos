{ pkgs, ... }:
{
  environment.systemPackages = [
    pkgs.libheif
    pkgs.libheif.out
  ];
  environment.pathsToLink = [ "share/thumbnailers" ];

  programs.thunar = {
    enable = true;
    plugins = with pkgs.xfce; [
      thunar-volman
      thunar-archive-plugin
    ];
  };
  services.tumbler.enable = true;
  services.gvfs.enable = true;
}
