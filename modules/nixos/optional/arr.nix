{ pkgs, config, ... }:
let
  gluetunAuth = pkgs.writeText "config.toml" ''
    [[roles]]
    name = "public"
    routes = ["GET /v1/publicip/ip"]
    auth = "none"
  '';
in
{
  virtualisation.oci-containers.backend = "docker";

  systemd.services = {
    prepare-expressvpn-credentials = {
      description = "Split ExpressVPN credentials for Gluetun";
      after = [ "sops-nix.service" ];
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        mkdir -p /run/expressvpn
        ${pkgs.gnused}/bin/sed -n '1p' ${
          config.sops.secrets."expressvpn_credentials".path
        } > /run/expressvpn/user
        ${pkgs.gnused}/bin/sed -n '2p' ${
          config.sops.secrets."expressvpn_credentials".path
        } > /run/expressvpn/password
        chmod 400 /run/expressvpn/user /run/expressvpn/password
      '';
    };
    docker-gluetun.after = [ "prepare-expressvpn-credentials.service" ];
    docker-qbittorrent.after = [ "prepare-expressvpn-credentials.service" ];
    docker-sonarr.after = [ "prepare-expressvpn-credentials.service" ];
    docker-radarr.after = [ "prepare-expressvpn-credentials.service" ];
    docker-prowlarr.after = [ "prepare-expressvpn-credentials.service" ];
    docker-bazarr.after = [ "prepare-expressvpn-credentials.service" ];
  };

  virtualisation.oci-containers.containers = {
    gluetun = {
      image = "qmcgaw/gluetun:latest";
      ports = [
        "8080:8080"
        "9696:9696"
        "8989:8989"
        "7878:7878"
        "8000:8000"
        "6767:6767"
      ];
      volumes = [
        "/srv/gluetun:/gluetun"
        "${gluetunAuth}:/gluetun/auth/config.toml:ro"
        "/run/expressvpn/user:/run/secrets/openvpn_user:ro"
        "/run/expressvpn/password:/run/secrets/openvpn_password:ro"
      ];
      environment = {
        VPN_SERVICE_PROVIDER = "expressvpn";
        VPN_TYPE = "openvpn";
        OPENVPN_USER_SECRETFILE = "/run/secrets/openvpn_user";
        OPENVPN_PASSWORD_SECRETFILE = "/run/secrets/openvpn_password";
        SERVER_COUNTRIES = "USA";
        FIREWALL_OUTBOUND_SUBNETS = "100.64.0.0/10";
        HTTP_CONTROL_SERVER_LOG = "off";
      };
      extraOptions = [
        "--cap-add=NET_ADMIN"
        "--device=/dev/net/tun:/dev/net/tun"
      ];
    };

    qbittorrent = {
      image = "lscr.io/linuxserver/qbittorrent:latest";
      volumes = [
        "/srv/qbittorrent:/config"
        "/srv/media:/data"
      ];
      environment = {
        PUID = "1000";
        PGID = "1000";
        WEBUI_PORT = "8080";
      };
      dependsOn = [ "gluetun" ];
      extraOptions = [ "--network=container:gluetun" ];
    };

    prowlarr = {
      image = "lscr.io/linuxserver/prowlarr:latest";
      volumes = [
        "/srv/prowlarr:/config"
      ];
      environment = {
        PUID = "1000";
        PGID = "1000";
      };
      dependsOn = [ "gluetun" ];
      extraOptions = [ "--network=container:gluetun" ];
    };

    sonarr = {
      image = "lscr.io/linuxserver/sonarr:latest";
      volumes = [
        "/srv/sonarr:/config"
        "/srv/media:/data"
      ];
      environment = {
        PUID = "1000";
        PGID = "1000";
      };
      dependsOn = [ "gluetun" ];
      extraOptions = [ "--network=container:gluetun" ];
    };

    radarr = {
      image = "lscr.io/linuxserver/radarr:latest";
      volumes = [
        "/srv/radarr:/config"
        "/srv/media:/data"
      ];
      environment = {
        PUID = "1000";
        PGID = "1000";
      };
      dependsOn = [ "gluetun" ];
      extraOptions = [ "--network=container:gluetun" ];
    };

    bazarr = {
      image = "lscr.io/linuxserver/bazarr:latest";
      volumes = [
        "/srv/bazarr:/config"
        "/srv/media:/data"
      ];
      environment = {
        PUID = "1000";
        PGID = "1000";
      };
      dependsOn = [ "gluetun" ];
      extraOptions = [ "--network=container:gluetun" ];
    };

    seerr = {
      image = "ghcr.io/seerr-team/seerr:latest";
      ports = [ "5055:5055" ];
      volumes = [
        "/srv/seerr:/app/config"
      ];
      environment = {
        TZ = "America/New_York";
      };
      extraOptions = [ "--init" ];
    };
  };

  systemd.tmpfiles.rules = [
    "d /srv/gluetun 0755 root root -"
    "d /srv/qbittorrent 0755 root root -"
    "d /srv/prowlarr 0755 root root -"
    "d /srv/sonarr 0755 root root -"
    "d /srv/radarr 0755 root root -"
    "d /srv/bazarr 0755 root root -"
    "d /srv/seerr 0755 1000 1000 -"
    "d /srv/media 0755 root root -"
    "d /srv/media/downloads 0755 root root -"
    "d /srv/media/movies 0755 root root -"
    "d /srv/media/tv 0755 root root -"
  ];

  networking.firewall.allowedTCPPorts = [
    8000
    8080
    9696
    8989
    7878
    6767
    5055
  ];
}
