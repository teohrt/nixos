{ pkgs, ... }:
let
  backgroundGif = ../../../assets/mountain-clouds.gif;

  dockerYaml = pkgs.writeText "docker.yaml" ''
    local:
      socket: /var/run/docker.sock
  '';

  servicesYaml = pkgs.writeText "services.yaml" ''
    - Media:
        - Jellyfin:
            href: http://alpha:8096
            icon: jellyfin.png
            description: "Media server · :8096"
            server: local
            container: jellyfin
            showStats: true
        - Immich:
            href: http://alpha:2283
            icon: sh-immich
            description: "Photo backup · :2283"
            server: local
            container: immich-server
            showStats: true
        - RomM:
            href: http://alpha:8085
            icon: sh-romm
            description: "Retro games · :8085"
            server: local
            container: romm
            showStats: true
    - Downloads:
        - Seerr:
            href: http://alpha:5055
            icon: sh-overseerr
            description: "Media requests · :5055"
            server: local
            container: seerr
            showStats: true
        - qBittorrent:
            href: http://alpha:8080
            icon: qbittorrent.png
            description: "Torrent client · :8080"
            server: local
            container: qbittorrent
            showStats: true
        - Prowlarr:
            href: http://alpha:9696
            icon: prowlarr.png
            description: "Indexers · :9696"
            server: local
            container: prowlarr
            showStats: true
        - Radarr:
            href: http://alpha:7878
            icon: radarr.png
            description: "Movies · :7878"
            server: local
            container: radarr
            showStats: true
        - Sonarr:
            href: http://alpha:8989
            icon: sonarr.png
            description: "TV shows · :8989"
            server: local
            container: sonarr
            showStats: true
        - FlareSolverr:
            icon: sh-flaresolverr
            description: "CAPTCHA solver · :8191"
            server: local
            container: flaresolverr
            showStats: true
    - Network:
        - Portainer:
            href: http://alpha:9443
            icon: portainer.png
            description: "Container management · :9443"
            server: local
            container: portainer
            showStats: true
        - File Browser:
            href: http://alpha:8082
            icon: filebrowser.png
            description: "File manager · :8082"
            server: local
            container: filebrowser
            showStats: true
        - xyOps:
            href: http://alpha:5522
            icon: mdi-folder-sync-outline
            description: "File mirroring · :5522"
            server: local
            container: xyops
            showStats: true
        - Authentik:
            href: http://alpha:9090
            icon: sh-authentik
            description: "SSO / forward auth · :9090"
            server: local
            container: authentik-server
            showStats: true
        - Authentik Worker:
            icon: sh-authentik
            description: "Background tasks"
            server: local
            container: authentik-worker
            showStats: true
        - Authentik DB:
            icon: postgres.png
            description: "PostgreSQL"
            server: local
            container: authentik-postgres
            showStats: true
        - Gluetun:
            icon: sh-gluetun
            description: "VPN gateway · :8000"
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
    headerStyle: underlined
    statusStyle: dot
    showStats: true
    iconStyle: theme
    cardBlur: md
    blockStyle: refined
    background:
      image: /images/mountain-clouds.gif
      opacity: 60
    layout:
      Media:
        style: row
        columns: 3
      Downloads:
        style: row
        columns: 3
      Network:
        style: row
        columns: 3
        useEqualHeights: true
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
    image = "ghcr.io/gethomepage/homepage:v2.9.1@sha256:62d91aa40aaa6ce04facb0d378d683f0b1e1b55c5d529153ecf589d87e5fd35e";
    ports = [ "3000:3000" ];
    volumes = [
      "/var/run/docker.sock:/var/run/docker.sock:ro"
      "/sys:/sys:ro"
      "${dockerYaml}:/app/config/docker.yaml:ro"
      "${servicesYaml}:/app/config/services.yaml:ro"
      "${widgetsYaml}:/app/config/widgets.yaml:ro"
      "${settingsYaml}:/app/config/settings.yaml:ro"
      "${bookmarksYaml}:/app/config/bookmarks.yaml:ro"
      "${backgroundGif}:/app/public/images/mountain-clouds.gif:ro"
    ];
    environment = {
      HOMEPAGE_ALLOWED_HOSTS = "*";
    };
    extraOptions = [ "--add-host=alpha:host-gateway" ];
  };

  networking.firewall.allowedTCPPorts = [ 3000 ];
}
