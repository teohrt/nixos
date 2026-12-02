{ pkgs, ... }:
let
  dockerYaml = pkgs.writeText "docker.yaml" ''
    local:
      socket: /var/run/docker.sock
  '';

  servicesYaml = pkgs.writeText "services.yaml" ''
    - Media:
        - Jellyfin:
            href: http://alpha:8096
            icon: jellyfin.png
            description: Media server
            server: local
            container: jellyfin
            showStats: true
        - Seerr:
            href: http://alpha:5055
            icon: sh-overseerr
            description: Media requests
            server: local
            container: seerr
            showStats: true
        - Immich:
            href: http://alpha:2283
            icon: sh-immich
            description: Photo backup
            server: local
            container: immich-server
            showStats: true
    - Downloads:
        - qBittorrent:
            href: http://alpha:8080
            icon: qbittorrent.png
            description: Torrent client
            server: local
            container: qbittorrent
            showStats: true
        - Sonarr:
            href: http://alpha:8989
            icon: sonarr.png
            description: TV shows
            server: local
            container: sonarr
            showStats: true
        - Radarr:
            href: http://alpha:7878
            icon: radarr.png
            description: Movies
            server: local
            container: radarr
            showStats: true
        - Prowlarr:
            href: http://alpha:9696
            icon: prowlarr.png
            description: Indexers
            server: local
            container: prowlarr
            showStats: true
        - Bazarr:
            href: http://alpha:6767
            icon: bazarr.png
            description: Subtitles
            server: local
            container: bazarr
            showStats: true
    - Network:
        - Gluetun:
            icon: sh-gluetun
            description: VPN gateway
            server: local
            container: gluetun
            showStats: true
            widget:
              type: gluetun
              url: http://alpha:8000
  '';

  widgetsYaml = pkgs.writeText "widgets.yaml" ''
    - resources:
        cpu: true
        memory: true
        disk: /
        uptime: true
        network: enp1s0
  '';

  settingsYaml = pkgs.writeText "settings.yaml" ''
    title: Trace's Homelab
    hideVersion: true
    theme: dark
    color: slate
    headerStyle: clean
    statusStyle: dot
    showStats: true
    iconStyle: theme
    cardBlur: sm
    blockStyle: refined
    background:
      image: https://images.unsplash.com/photo-1544077960-604201fe74bc?auto=format&fit=crop&w=2560&q=80
      blur: sm
      saturate: 50
      brightness: 50
      opacity: 50
    layout:
      Media:
        style: row
        columns: 3
      Downloads:
        style: row
        columns: 5
      Network:
        style: row
        columns: 1
  '';

  bookmarksYaml = pkgs.writeText "bookmarks.yaml" ''
    - Admin:
        - Tailscale:
            - icon: sh-tailscale
              href: https://console.tailscale.com/admin/machines
  '';
in
{
  virtualisation.oci-containers.backend = "docker";
  virtualisation.oci-containers.containers.homepage = {
    image = "ghcr.io/gethomepage/homepage:latest";
    ports = [ "3000:3000" ];
    volumes = [
      "/var/run/docker.sock:/var/run/docker.sock:ro"
      "/sys:/sys:ro"
      "${dockerYaml}:/app/config/docker.yaml:ro"
      "${servicesYaml}:/app/config/services.yaml:ro"
      "${widgetsYaml}:/app/config/widgets.yaml:ro"
      "${settingsYaml}:/app/config/settings.yaml:ro"
      "${bookmarksYaml}:/app/config/bookmarks.yaml:ro"
    ];
    environment = {
      HOMEPAGE_ALLOWED_HOSTS = "*";
    };
  };

  networking.firewall.allowedTCPPorts = [ 3000 ];
}
