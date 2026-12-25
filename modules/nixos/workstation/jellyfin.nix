# On-demand Jellyfin: streams the user's own files (~/Videos etc.) to tailnet
# and LAN devices. Never starts at boot; toggle via Super+T → "Start/Stop
# Jellyfin" (or `systemctl start|stop jellyfin`, no password needed).
# Libraries are added once in the web UI at http://localhost:8096.
# Separate from alpha's homelab Jellyfin.
{
  lib,
  pkgs,
  username,
  ...
}:
{
  services.jellyfin = {
    enable = true;
    # Run as the desktop user so it can read media in $HOME without ACLs.
    user = username;
    # 8096/8920 TCP, 1900/7359 UDP (LAN discovery). Open even while stopped,
    # but nothing listens then. Tailnet access doesn't need this
    # (tailscale0 is trusted, see core/tailscale.nix).
    openFirewall = true;
  };

  # Installed but not started at boot.
  systemd.services.jellyfin.wantedBy = lib.mkForce [ ];

  # Let the user start/stop/restart jellyfin.service (only) without auth.
  security.polkit.extraConfig = ''
    polkit.addRule(function(action, subject) {
      if (action.id == "org.freedesktop.systemd1.manage-units" &&
          action.lookup("unit") == "jellyfin.service" &&
          subject.user == "${username}") {
        var verb = action.lookup("verb");
        if (verb == "start" || verb == "stop" || verb == "restart") {
          return polkit.Result.YES;
        }
      }
    });
  '';

  home-manager.sharedModules = [
    {
      desktop.toggleMenu.entries.jellyfin = {
        label = ''
          systemctl is-active --quiet jellyfin && echo "Stop Jellyfin" || echo "Start Jellyfin"
        '';
        run = ''
          if [[ "$1" == "Stop Jellyfin" ]]; then
            if systemctl stop jellyfin; then
              notify -u low "Jellyfin" "Stopped"
            else
              notify -u critical "Jellyfin" "Failed to stop — see journalctl -u jellyfin"
            fi
            return
          fi
          if ! systemctl start jellyfin; then
            notify -u critical "Jellyfin" "Failed to start — see journalctl -u jellyfin"
            return
          fi
          lan_ip=$(${pkgs.iproute2}/bin/ip route get 1.1.1.1 2>/dev/null | awk '{ for (i=1;i<=NF;i++) if ($i=="src") { print $(i+1); exit } }')
          notify "Jellyfin started" "Tailnet: http://$(hostname):8096\nLAN: http://''${lan_ip:-unknown}:8096"
        '';
      };
    }
  ];
}
