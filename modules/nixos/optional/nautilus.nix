{ pkgs, ... }:
{
  environment.systemPackages = [
    pkgs.libheif
    pkgs.libheif.out
  ];
  environment.pathsToLink = [ "share/thumbnailers" ];

  programs.dconf.profiles.user.databases = [
    {
      settings."org/gnome/nautilus/preferences".default-folder-viewer = "list-view";
    }
  ];
}
