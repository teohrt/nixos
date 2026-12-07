{ pkgs, inputs, ... }:
{
  environment.systemPackages = with pkgs; [
    git
    neovim
    eza
    cifs-utils
    croc
    dnsutils
    fzf
    gawk
    gnumake
    home-manager
    localsend
    inputs.workmux.packages.${stdenv.hostPlatform.system}.default
    jq
    lazydocker
    qbittorrent
    ripgrep
    stow
    tmux
    tree
    vlc
    which
    zoxide
  ];
}
