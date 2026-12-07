{ pkgs, ... }:
let
  configYaml = pkgs.writeText "config.yaml" ''
    server:
      sources:
        - path: /srv
          config:
            defaultEnabled: true
    auth:
      methods:
        password:
          enabled: true
  '';
in
{
  virtualisation.oci-containers.backend = "docker";
  virtualisation.oci-containers.containers.filebrowser = {
    image = "ghcr.io/gtsteffaniak/filebrowser:stable";
    ports = [ "8082:80" ];
    volumes = [
      "/srv:/srv"
      "/srv/filebrowser/data:/home/filebrowser/data"
      "${configYaml}:/home/filebrowser/data/config.yaml:ro"
    ];
  };

  systemd.tmpfiles.rules = [
    "d /srv/filebrowser 0755 1000 1000 -"
    "d /srv/filebrowser/data 0755 1000 1000 -"
  ];

  networking.firewall.allowedTCPPorts = [ 8082 ];
}
