{ pkgs, ... }:
{
  environment.systemPackages = with pkgs; [
    kitty
    nixos-anywhere
    vscode
    nerd-fonts.jetbrains-mono
    satty
    vlc
    qbittorrent
    home-manager
  ];

  xdg.mime.defaultApplications = {
    "inode/directory" = "thunar.desktop";
    "image/png" = "satty.desktop";
    "image/jpeg" = "satty.desktop";
    "image/gif" = "satty.desktop";
    "image/webp" = "satty.desktop";
    "image/bmp" = "satty.desktop";
    "image/tiff" = "satty.desktop";
  };
}
