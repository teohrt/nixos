# On-demand Jellyfin: streams the user's own files (~/Videos etc.) to tailnet
# and LAN devices. Never starts at boot; toggle via Super+T → "Start/Stop
# Jellyfin" (or `systemctl start|stop jellyfin`, no password needed).
# Libraries are added once in the web UI at http://localhost:8096.
# Separate from alpha's homelab Jellyfin.
{ lib, username, ... }:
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
}
