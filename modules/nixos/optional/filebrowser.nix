{ pkgs, config, ... }:
let
  configYaml = pkgs.writeText "config.yaml" ''
    server:
      sources:
        - path: /srv
          config:
            defaultEnabled: true
    auth:
      methods:
        # Login comes from Authentik (authentik.nix): the proxy sends the
        # username, plus a role header making every allowed user an admin.
        # Only reachable through the proxy, since it binds the docker bridge.
        password:
          enabled: false
        proxy:
          enabled: true
          header: X-Authentik-Username
          groupsClaim: X-Filebrowser-Role
          adminGroup: admin
  '';
in
{
  virtualisation.oci-containers.backend = "docker";
  virtualisation.oci-containers.containers.filebrowser = {
    image = "ghcr.io/gtsteffaniak/filebrowser:stable";
    ports = [ "${config.homelab.dockerBridge}:8082:80" ]; # docker bridge only; ingress via Authentik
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
}
