{ pkgs, config, ... }:
let
  network = "immich";
in
{
  sops = {
    secrets = {
      "immich_db_password" = {
        sopsFile = ../../../../secrets/homelab.yaml;
        mode = "0400";
      };
    };

    templates."immich-db.env".content = "DB_PASSWORD=${
      config.sops.placeholder."immich_db_password"
    }\nPOSTGRES_PASSWORD=${config.sops.placeholder."immich_db_password"}\n";
  };

  virtualisation.oci-containers.backend = "docker";

  systemd.services = {
    init-immich-network = {
      description = "Create Docker network for Immich";
      after = [
        "network.target"
        "docker.service"
      ];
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
    docker-immich-server.after = [ "init-immich-network.service" ];
    docker-immich-machine-learning.after = [ "init-immich-network.service" ];
    docker-immich-redis.after = [ "init-immich-network.service" ];
    docker-immich-postgres.after = [ "init-immich-network.service" ];
  };

  virtualisation.oci-containers.containers = {
    immich-server = {
      image = "ghcr.io/immich-app/immich-server:v4.0.1@sha256:f77527b0defb6cb2a031913d654664096258383d80888cae77c15661b9593907";
      # Host loopback only; clients use http://alpha:2283 over the tailnet,
      # served by nginx (authentik.nix).
      ports = [ "127.0.0.1:${toString (config.homelab.backendPort 2283)}:2283" ];
      volumes = [
        "/mnt/beta_photos:/data" # on beta (../mount-beta-data.nix)
        "/srv/immich/thumbs:/data/thumbs" # on alpha's SSD, for fast scrolling
        # Re-downloadable data (reverse geocoding first); v4 asks for it mounted.
        "/srv/immich/cache:/cache"
        "/etc/localtime:/etc/localtime:ro"
      ];
      environment = {
        DB_HOSTNAME = "immich-postgres";
        DB_USERNAME = "immich";
        DB_DATABASE_NAME = "immich";
        REDIS_HOSTNAME = "immich-redis";
      };
      environmentFiles = [
        config.sops.templates."immich-db.env".path
      ];
      dependsOn = [
        "immich-redis"
        "immich-postgres"
      ];
      extraOptions = [ "--network=${network}" ];
    };

    immich-machine-learning = {
      image = "ghcr.io/immich-app/immich-machine-learning:v4.0.1@sha256:0d8d2f2fcb6da353f4b1ed033300f96748b4a22153bea0d7c47f95053637ccc5";
      volumes = [
        "immich-model-cache:/cache"
      ];
      extraOptions = [ "--network=${network}" ];
    };

    immich-redis = {
      image = "docker.io/valkey/valkey:9.2.2@sha256:4f4df4329a2987d49cc51196136f523cbba2f8bd331cca23a7d85ca058e2d28d";
      extraOptions = [ "--network=${network}" ];
    };

    immich-postgres = {
      image = "ghcr.io/immich-app/postgres:14-vectorchord0.4.3-pgvectors0.2.0@sha256:bcf63357191b76a916ae5eb93464d65c07511da41e3bf7a8416db519b40b1c23";
      environment = {
        POSTGRES_USER = "immich";
        POSTGRES_DB = "immich";
        POSTGRES_INITDB_ARGS = "--data-checksums";
      };
      environmentFiles = [
        config.sops.templates."immich-db.env".path
      ];
      volumes = [
        "/srv/immich/postgres:/var/lib/postgresql/data"
      ];
      extraOptions = [
        "--network=${network}"
        "--shm-size=128mb"
      ];
    };
  };

  systemd.tmpfiles.rules = [
    "d /srv/immich 0755 root root -"
    "d /srv/immich/thumbs 0755 root root -"
    "d /srv/immich/cache 0755 root root -"
    "d /srv/immich/postgres 0755 root root -"
  ];
}
