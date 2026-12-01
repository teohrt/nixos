{ pkgs, ... }:
let
  servicesYaml = pkgs.writeText "services.yaml" ''
    - Media:
        - Jellyfin:
            href: http://alpha:8096
            icon: jellyfin.png
            description: Media server
        - Immich:
            href: http://alpha:2283
            icon: sh-immich
            description: Photo backup
  '';

  widgetsYaml = pkgs.writeText "widgets.yaml" ''
    - resources:
        cpu: true
        memory: true
        disk: /
  '';

  settingsYaml = pkgs.writeText "settings.yaml" ''
    title: Alpha
    hideVersion: true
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
