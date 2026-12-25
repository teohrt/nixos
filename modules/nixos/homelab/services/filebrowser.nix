{ pkgs, config, ... }:
let
  # File Browser trusts the proxy headers below from any source, so nothing
  # but nginx may be able to connect to it. It sits alone on its own docker
  # network and publishes only on host loopback: containers can't reach host
  # loopback and no other container shares the network, so only host
  # processes can connect (nginx, but also anything else on alpha that can
  # reach loopback).
  network = "filebrowser";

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
        # These headers are trusted from whoever connects; see `network`.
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
    ports = [ "127.0.0.1:${toString (config.homelab.backendPort 8082)}:80" ]; # host loopback only; ingress via Authentik
    volumes = [
      "/srv:/srv"
      "/srv/filebrowser/data:/home/filebrowser/data"
      "${configYaml}:/home/filebrowser/data/config.yaml:ro"
    ];
    extraOptions = [ "--network=${network}" ];
  };

  systemd.services = {
    # oci-containers can't create networks; make sure it exists before File Browser starts.
    init-filebrowser-network = {
      after = [ "docker.service" ];
      requires = [ "docker.service" ];
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        ${pkgs.docker}/bin/docker network inspect ${network} >/dev/null 2>&1 || \
          ${pkgs.docker}/bin/docker network create ${network}
      '';
    };
    docker-filebrowser = {
      after = [ "init-filebrowser-network.service" ];
      requires = [ "init-filebrowser-network.service" ];
    };
  };

  systemd.tmpfiles.rules = [
    "d /srv/filebrowser 0755 1000 1000 -"
    "d /srv/filebrowser/data 0755 1000 1000 -"
  ];
}
