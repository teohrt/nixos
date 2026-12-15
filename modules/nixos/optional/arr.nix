{ pkgs, config, ... }:
let
  gluetunAuth = pkgs.writeText "config.toml" ''
    [[roles]]
    name = "public"
    routes = ["GET /v1/publicip/ip"]
    auth = "none"
  '';

  tz = "Etc/UTC";

  qbtConf = "/srv/qbittorrent/qBittorrent/qBittorrent.conf";
  # qBittorrent's WebUI password format: PBKDF2-HMAC-SHA512, 100k rounds, 16-byte salt.
  qbtHash = pkgs.writeScript "qbt-password-hash" ''
    #!${pkgs.python3}/bin/python3
    import base64, hashlib, os, sys
    pw = open(sys.argv[1], "rb").read().rstrip(b"\n")
    salt = os.urandom(16)
    key = hashlib.pbkdf2_hmac("sha512", pw, salt, 100000)
    b64 = lambda b: base64.b64encode(b).decode()
    print(f'"@ByteArray({b64(salt)}:{b64(key)})"')
  '';

  # docker0 gateway; qBittorrent publishes its WebUI only here.
  dockerBridge = "172.17.0.1";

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
    docker-qbittorrent = {
      after = [ "prepare-expressvpn-credentials.service" ];
      # WebUI login is root + the sops password, which the Authentik proxy also
      # sends (authentik.nix). Sonarr/Radarr use qBittorrent's API key instead,
      # which lives in its config (docs/homelab.md). qBittorrent rewrites its
      # config on exit, so this is reapplied on every start.
      preStart = ''
        install -d -o ${commonEnv.PUID} -g ${commonEnv.PGID} ${dirOf qbtConf}
        [ -e ${qbtConf} ] || install -o ${commonEnv.PUID} -g ${commonEnv.PGID} /dev/null ${qbtConf}
        webui() { ${pkgs.crudini}/bin/crudini --inplace --ini-options=nospace --set ${qbtConf} WebUI "$1" "$2"; }
        webui Username root
        webui Password_PBKDF2 "$(${qbtHash} ${config.sops.secrets."qbittorrent_password".path})"
        webui AuthSubnetWhitelistEnabled false
      '';
    };
  };

  virtualisation.oci-containers.containers = {
    gluetun = {
      image = "qmcgaw/gluetun:latest";
      ports = [
        # qBittorrent WebUI on the docker bridge only, so containers reach it
        # directly. Browser ingress on :8080 goes through Authentik (authentik.nix).
        "${dockerBridge}:8080:8080"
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

    "d /srv/seerr 0755 1000 1000 -"
    "d /srv/data 0755 root root -"
    "d /srv/data/torrents 0755 1000 1000 -"
    "d /srv/data/torrents/movies 0755 1000 1000 -"
    "d /srv/data/torrents/tv 0755 1000 1000 -"
    "d /srv/data/media 0755 1000 1000 -"
    "d /srv/data/media/movies 0755 1000 1000 -"
    "d /srv/data/media/tv 0755 1000 1000 -"
  ];

  # Containers reaching qBittorrent on the bridge (172.17.0.1:8080) arrive on
  # docker0 and hit the host firewall; browser ingress is opened in authentik.nix.
  networking.firewall.interfaces.docker0.allowedTCPPorts = [ 8080 ];

  networking.firewall.allowedTCPPorts = [
    8000
    9696
    8989
    7878

    5055
    8191
  ];
}
