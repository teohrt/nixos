{ username, ... }:
{
  imports = [
    ./user-apps.nix
    ./claude-mcp.nix
    ./desktop/hyprland.nix
    ./desktop/toggle-menu.nix
    ./desktop/remind.nix
    ./desktop/noctalia.nix
    ./desktop/walker.nix
    ./desktop/hypridle
    ./apps/kitty.nix
    ./apps/browser-chooser.nix
    ./apps/firefox.nix
    ./apps/slack.nix
    ./apps/vscode.nix
    ./apps/obsidian.nix
    ./apps/spicetify.nix
    ./apps/claude-desktop.nix
    ./ssh.nix
  ];

  home = {
    inherit username;
    homeDirectory = "/home/${username}";
    stateVersion = "25.11";
  };

  programs.btop.enable = true;
  programs.zsh.enable = false;
}
