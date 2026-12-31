{ pkgs, config, ... }:
let
  network = "romm";
  port = 8085;
in
{
  sops = {
    secrets = {
      "romm_db_password" = {
        sopsFile = ../../../../secrets/homelab.yaml;
        mode = "0400";
      };
      "romm_db_root_password" = {
        sopsFile = ../../../../secrets/homelab.yaml;
        mode = "0400";
      };
      # Signs RomM's session tokens.
      "romm_auth_secret_key" = {
        sopsFile = ../../../../secrets/homelab.yaml;
        mode = "0400";
      };
    };

    templates."romm.env".content = ''
      DB_PASSWD=${config.sops.placeholder."romm_db_password"}
      ROMM_AUTH_SECRET_KEY=${config.sops.placeholder."romm_auth_secret_key"}
    '';

    templates."romm-db.env".content = ''
      MARIADB_PASSWORD=${config.sops.placeholder."romm_db_password"}
      MARIADB_ROOT_PASSWORD=${config.sops.placeholder."romm_db_root_password"}
    '';
  };

  virtualisation.oci-containers.backend = "docker";

  systemd.services = {
    init-romm-network = {
      description = "Create Docker network for RomM";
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
    docker-romm.after = [ "init-romm-network.service" ];
    docker-romm-db.after = [ "init-romm-network.service" ];
  };

  virtualisation.oci-containers.containers = {
    romm = {
      image = "rommapp/romm:5.5.2@sha256:2a25d29b01e74189b6d64565a9a71ca4c5bd578a2acf45abdc13477599da7076";
      # Host loopback only; browsers use http://alpha:8085 over the tailnet,
      # served by nginx (authentik.nix).
      ports = [ "127.0.0.1:${toString (config.homelab.backendPort port)}:8080" ];
      volumes = [
        # ROMs live at /srv/data/roms/<platform>/ (RomM's "roms/<platform>"
        # layout). Firmware RomM stores under library/bios lands in
        # /srv/romm/library, so the ROM folder only holds games.
        "/srv/romm/library:/romm/library"
        "/srv/data/roms:/romm/library/roms"
        "/srv/romm/assets:/romm/assets" # uploaded saves and states
        "/srv/romm/config:/romm/config"
        "/srv/romm/resources:/romm/resources" # scraped covers and screenshots
        "/srv/romm/redis-data:/redis-data" # RomM's bundled Redis (task queue)
      ];
      environment = {
        DB_HOST = "romm-db";
        DB_NAME = "romm";
        DB_USER = "romm";
        # Metadata without an API key; add IGDB/ScreenScraper keys for more.
        HASHEOUS_API_ENABLED = "true";
      };
      environmentFiles = [ config.sops.templates."romm.env".path ];
      # RomM exits if the database isn't accepting connections yet; systemd
      # restarts it until MariaDB is up.
      dependsOn = [ "romm-db" ];
      extraOptions = [ "--network=${network}" ];
    };

    romm-db = {
      image = "mariadb:11.8.10@sha256:2b25eed044d8a905fc485627cd479a424b44561ae5f5a39b63cc3e89edbb20d8";
      environment = {
        MARIADB_DATABASE = "romm";
        MARIADB_USER = "romm";
      };
      environmentFiles = [ config.sops.templates."romm-db.env".path ];
      volumes = [ "/srv/romm/db:/var/lib/mysql" ];
      extraOptions = [ "--network=${network}" ];
    };
  };

  # The RomM image runs as uid 1000; MariaDB's entrypoint chowns its own dir.
  systemd.tmpfiles.rules = [
    "d /srv/data/roms 0755 1000 1000 -"
    "d /srv/romm 0755 root root -"
    "d /srv/romm/library 0755 1000 1000 -"
    "d /srv/romm/assets 0755 1000 1000 -"
    "d /srv/romm/config 0755 1000 1000 -"
    "d /srv/romm/resources 0755 1000 1000 -"
    "d /srv/romm/redis-data 0755 1000 1000 -"
    "d /srv/romm/db 0755 root root -"
  ];
}
