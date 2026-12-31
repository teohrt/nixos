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
    inputs.workmux.packages.${stdenv.hostPlatform.system}.default
    jq
    lazydocker
    ripgrep
    stow
    tmux
    tree
    which
    zoxide
  ];
}
