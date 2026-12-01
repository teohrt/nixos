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
        - Immich:
            href: http://alpha:2283
            icon: sh-immich
            description: Photo backup
            server: local
            container: immich-server
            showStats: true
  '';

  widgetsYaml = pkgs.writeText "widgets.yaml" ''
    - resources:
        label: System
        cpu: true
        memory: true
        disk: /
    - resources:
        label: Network
        network: enp1s0
  '';

  settingsYaml = pkgs.writeText "settings.yaml" ''
    title: Alpha
    hideVersion: true
    statusStyle: dot
    showStats: true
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
