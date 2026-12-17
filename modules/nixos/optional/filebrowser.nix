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
    image = "ghcr.io/gtsteffaniak/filebrowser:2.1.0-stable@sha256:17de8d0ac6a6bcfd5ef9aca43d6c0aa2fd031a07d6ee9b8a3b7c6c646efe35bf";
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
