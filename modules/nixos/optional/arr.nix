{
  pkgs,
  lib,
  config,
  ...
}:
let
  gluetunAuth = pkgs.writeText "config.toml" ''
    [[roles]]
    name = "public"
    routes = ["GET /v1/publicip/ip"]
    auth = "none"
  '';

  tz = "Etc/UTC";

  qbtConf = "/srv/qbittorrent/qBittorrent/qBittorrent.conf";

  # docker0 gateway. The WebUIs below publish only here, and every request
  # reaching them (other containers, host nginx in authentik.nix) comes from
  # this address, because docker's port proxy rewrites the source.
  dockerBridge = config.homelab.dockerBridge;

  # Behind Authentik (authentik.nix), published on the docker bridge only so
  # containers keep reaching them at alpha:<port>. Their own login is off
  # (External = handled by the proxy): Authentik is the only ingress.
  arrApps = {
    sonarr.port = 8989;
    radarr.port = 7878;
    prowlarr.port = 9696;
  };

  arrContainer =
    name: app: extra:
    lib.recursiveUpdate {
      image = "lscr.io/linuxserver/${name}:latest";
      ports = [ "${dockerBridge}:${toString app.port}:${toString app.port}" ];
      volumes = [ "/srv/${name}:/config" ];
      environment = commonEnv // {
        "${lib.toUpper name}__AUTH__METHOD" = "External";
      };
      extraOptions = [ "--add-host=alpha:host-gateway" ];
    } extra;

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
      # No qBittorrent login for the docker bridge, matching the arr apps' External
      # auth: Authentik is the only ingress (authentik.nix). qBittorrent can't turn
      # its login off, so whitelist the bridge. It rewrites its config on exit,
      # so this is reapplied on every start.
      preStart = ''
        install -d -o ${commonEnv.PUID} -g ${commonEnv.PGID} ${dirOf qbtConf}
        [ -e ${qbtConf} ] || install -o ${commonEnv.PUID} -g ${commonEnv.PGID} /dev/null ${qbtConf}
        webui() { ${pkgs.crudini}/bin/crudini --inplace --ini-options=nospace --set ${qbtConf} WebUI "$1" "$2"; }
        webui AuthSubnetWhitelistEnabled true
        webui AuthSubnetWhitelist ${dockerBridge}/32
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

    prowlarr = arrContainer "prowlarr" arrApps.prowlarr { };
    sonarr = arrContainer "sonarr" arrApps.sonarr {
      volumes = [
        "/srv/sonarr:/config"
        "/srv/data:/data"
      ];
    };
    radarr = arrContainer "radarr" arrApps.radarr {
      volumes = [
        "/srv/radarr:/config"
        "/srv/data:/data"
      ];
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

  # Containers reaching qBittorrent and the arr apps on the bridge arrive on
  # docker0 and hit the host firewall; browser ingress is opened in authentik.nix.
  networking.firewall.interfaces.docker0.allowedTCPPorts = [
    8080
  ]
  ++ lib.mapAttrsToList (_: app: app.port) arrApps;

  networking.firewall.allowedTCPPorts = [
    8000
    5055
    8191
  ];
}
