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
      image = "ghcr.io/immich-app/immich-server:v3.4.2@sha256:fc880c1bf665b4aab1e74c15e56ab871225989cd546536e6b77e771869af06bd";
      # Host loopback only; clients use http://alpha:2283 over the tailnet,
      # served by nginx (authentik.nix).
      ports = [ "127.0.0.1:${toString (config.homelab.backendPort 2283)}:2283" ];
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
      image = "ghcr.io/immich-app/immich-machine-learning:v3.4.2@sha256:739405742a79bd7447227c553bb62ed5491aa36acf00bc667af7f9c93b6fae91";
      volumes = [
        "immich-model-cache:/cache"
      ];
      environment = {
        MACHINE_LEARNING_MODEL_REVISION = "v2";
      };
      extraOptions = [ "--network=${network}" ];
    };

    immich-redis = {
      image = "docker.io/valkey/valkey:9.2.2@sha256:1789cb9924bde095461d6d1f4543deefa5929aaff7808a86f4b8f0f275a60b91";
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
    "d /srv/immich/upload 0755 root root -"
    "d /srv/immich/postgres 0755 root root -"
  ];
}
