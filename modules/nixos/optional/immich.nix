{ pkgs, config, ... }:
let
  network = "immich";
in
{
  sops.templates."immich-db.env".content = "DB_PASSWORD=${
    config.sops.placeholder."immich_db_password"
  }\nPOSTGRES_PASSWORD=${config.sops.placeholder."immich_db_password"}\n";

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
      image = "ghcr.io/immich-app/immich-server:release";
      ports = [ "2283:2283" ];
      volumes = [
        "/srv/immich/upload:/data"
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
      image = "ghcr.io/immich-app/immich-machine-learning:release";
      volumes = [
        "immich-model-cache:/cache"
      ];
      environment = {
        MACHINE_LEARNING_MODEL_REVISION = "v2";
      };
      extraOptions = [ "--network=${network}" ];
    };

    immich-redis = {
      image = "docker.io/valkey/valkey:9";
      extraOptions = [ "--network=${network}" ];
    };

    immich-postgres = {
      image = "ghcr.io/immich-app/postgres:14-vectorchord0.4.3-pgvectors0.2.0";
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
    "d /srv/immich/upload 0755 root root -"
    "d /srv/immich/postgres 0755 root root -"
  ];

  networking.firewall.allowedTCPPorts = [ 2283 ];
}
