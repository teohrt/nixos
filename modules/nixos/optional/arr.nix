{ pkgs, config, ... }:
let
  gluetunAuth = pkgs.writeText "config.toml" ''
    [[roles]]
    name = "public"
    routes = ["GET /v1/publicip/ip"]
    auth = "none"
  '';

  tz = "Etc/UTC";

  commonEnv = {
    PUID = "1000";
    PGID = "1000";
    TZ = tz;
  };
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
  };

  virtualisation.oci-containers.containers = {
    gluetun = {
      image = "qmcgaw/gluetun:latest";
      ports = [
        "8080:8080"
        "8000:8000"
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
        # LAN for local access + Tailscale CGNAT for remote access
        FIREWALL_OUTBOUND_SUBNETS = "192.168.1.0/24,100.64.0.0/10";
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
        "/srv/data:/data"
      ];
      environment = commonEnv // {
        WEBUI_PORT = "8080";
      };
      dependsOn = [ "gluetun" ];
      extraOptions = [ "--network=container:gluetun" ];
    };

    prowlarr = {
      image = "lscr.io/linuxserver/prowlarr:latest";
      ports = [ "9696:9696" ];
      volumes = [
        "/srv/prowlarr:/config"
      ];
      environment = commonEnv;
      extraOptions = [ "--add-host=alpha:host-gateway" ];
    };

    sonarr = {
      image = "lscr.io/linuxserver/sonarr:latest";
      ports = [ "8989:8989" ];
      volumes = [
        "/srv/sonarr:/config"
        "/srv/data:/data"
      ];
      environment = commonEnv;
      extraOptions = [ "--add-host=alpha:host-gateway" ];
    };

    radarr = {
      image = "lscr.io/linuxserver/radarr:latest";
      ports = [ "7878:7878" ];
      volumes = [
        "/srv/radarr:/config"
        "/srv/data:/data"
      ];
      environment = commonEnv;
      extraOptions = [ "--add-host=alpha:host-gateway" ];
    };

    bazarr = {
      image = "lscr.io/linuxserver/bazarr:latest";
      ports = [ "6767:6767" ];
      volumes = [
        "/srv/bazarr:/config"
        "/srv/data:/data"
      ];
      environment = commonEnv;
      extraOptions = [ "--add-host=alpha:host-gateway" ];
    };

    seerr = {
      image = "ghcr.io/seerr-team/seerr:latest";
      ports = [ "5055:5055" ];
      volumes = [
        "/srv/seerr:/app/config"
      ];
      environment = {
        TZ = tz;
      };
      extraOptions = [
        "--init"
        "--add-host=alpha:host-gateway"
      ];
    };

    flaresolverr = {
      image = "ghcr.io/flaresolverr/flaresolverr:latest";
      ports = [ "8191:8191" ];
      environment = {
        LOG_LEVEL = "info";
        LOG_HTML = "false";
        TZ = tz;
      };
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
    "d /srv/data 0755 root root -"
    "d /srv/data/torrents 0755 1000 1000 -"
    "d /srv/data/torrents/movies 0755 1000 1000 -"
    "d /srv/data/torrents/tv 0755 1000 1000 -"
    "d /srv/data/media 0755 1000 1000 -"
    "d /srv/data/media/movies 0755 1000 1000 -"
    "d /srv/data/media/tv 0755 1000 1000 -"
  ];

  networking.firewall.allowedTCPPorts = [
    8000
    8080
    9696
    8989
    7878
    6767
    5055
    8191
  ];
}
