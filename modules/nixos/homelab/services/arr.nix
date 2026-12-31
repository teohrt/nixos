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

  # docker0 gateway: the host as other containers see it (Homepage's Gluetun
  # widget reaches the control server here).
  dockerBridge = config.homelab.dockerBridge;
  inherit (config.homelab) backendPort;

  # The whole stack shares one docker network and the apps reach each other
  # by container name (http://sonarr:8989, http://qbittorrent:8080, ...).
  # Browsers go through nginx (authentik.nix): Authentik in front of the
  # WebUIs, Seerr as an open vhost with its own login. Everything publishes
  # only on host loopback, where nginx reaches it and containers can't.
  # Connections from the host arrive from this network's gateway.
  network = "arr";
  subnet = "172.30.1.0/24";
  gateway = "172.30.1.1";

  # The arr network is one trust zone: everything on it (these apps, Seerr,
  # Gluetun/qBittorrent, FlareSolverr) is assumed to fall together, so the
  # apps skip their own login for local addresses, i.e. the arr network and
  # nginx arriving from its gateway. What keeps everyone else out is that
  # nothing else is on this network and the WebUIs publish only on host
  # loopback, behind Authentik. The Forms login stays as a backstop for any
  # non-local source.
  arrApps = {
    sonarr = {
      port = 8989;
      image = "lscr.io/linuxserver/sonarr:4.0.20.3014-ls329@sha256:44b06045a98bc1f237b9ffefc4b28dab64cb29305e4a2a94875ae93b5224e4cc";
    };
    radarr = {
      port = 7878;
      image = "lscr.io/linuxserver/radarr:7.1.2.11103-ls332@sha256:70ac2568d013c5dbdd19c4d44096aa21bf6bd4f72df1c0acbb5a032074b3ca3d";
    };
    prowlarr = {
      port = 9696;
      image = "lscr.io/linuxserver/prowlarr:3.2.1.5871-ls174@sha256:e89b1e7cabe90c1764742170febaaf01bb8feb2e59c1bbcdb76a3db20fd33c3f";
    };
  };

  # Every container on the arr network except Gluetun drops NET_RAW: none of
  # them needs raw sockets, so none gets to forge packets or ARP replies.
  networkOptions = [
    "--network=${network}"
    "--cap-drop=NET_RAW"
  ];

  arrContainer =
    name: app: extra:
    lib.recursiveUpdate {
      inherit (app) image;
      ports = [ "127.0.0.1:${toString (backendPort app.port)}:${toString app.port}" ];
      volumes = [ "/srv/${name}:/config" ];
      environment = commonEnv // {
        "${lib.toUpper name}__AUTH__METHOD" = "Forms";
        "${lib.toUpper name}__AUTH__REQUIRED" = "DisabledForLocalAddresses";
        # Required with that setting (DNS-rebinding guard): the Host names the
        # app answers to. `alpha` for browsers via nginx, the container name
        # for the other arr apps and Seerr; localhost is always allowed.
        "${lib.toUpper name}__SERVER__ALLOWEDHOSTS" = "alpha,${name}";
      };
      extraOptions = networkOptions;
    } extra;

  commonEnv = {
    PUID = "1000";
    PGID = "1000";
    TZ = tz;
  };

  arrContainers = [
    "gluetun"
    "qbittorrent"
    "seerr"
    "flaresolverr"
  ]
  ++ lib.attrNames arrApps;
in
{
  virtualisation.oci-containers.backend = "docker";

  systemd.services = lib.mkMerge [
    {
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

      # oci-containers can't create networks; make sure it exists before any container starts.
      init-arr-network = {
        after = [ "docker.service" ];
        requires = [ "docker.service" ];
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        script = ''
          ${pkgs.docker}/bin/docker network inspect ${network} >/dev/null 2>&1 || \
            ${pkgs.docker}/bin/docker network create --subnet ${subnet} --gateway ${gateway} ${network}
        '';
      };
      docker-gluetun.after = [ "prepare-expressvpn-credentials.service" ];
      docker-qbittorrent = {
        after = [ "prepare-expressvpn-credentials.service" ];
        # No qBittorrent login inside the arr trust zone: nginx (which only
        # proxies after Authentik and arrives from the network's gateway) and
        # the arr apps all connect from the arr subnet. qBittorrent rewrites
        # its config on exit, so this is reapplied on every start.
        preStart = ''
          install -d -o ${commonEnv.PUID} -g ${commonEnv.PGID} ${dirOf qbtConf}
          [ -e ${qbtConf} ] || install -o ${commonEnv.PUID} -g ${commonEnv.PGID} /dev/null ${qbtConf}
          webui() { ${pkgs.crudini}/bin/crudini --inplace --ini-options=nospace --set ${qbtConf} WebUI "$1" "$2"; }
          webui AuthSubnetWhitelistEnabled true
          webui AuthSubnetWhitelist ${subnet}
        '';
      };
    }
    (lib.genAttrs (map (c: "docker-${c}") arrContainers) (_: {
      after = [ "init-arr-network.service" ];
      requires = [ "init-arr-network.service" ];
    }))
  ];

  virtualisation.oci-containers.containers = {
    gluetun = {
      image = "qmcgaw/gluetun:latest@sha256:d050761dc637462336d2eaf1e3e1b3edbe14f6c7c027236e9fa6d4d68d882591";
      ports = [
        # qBittorrent WebUI, for nginx only (Authentik on :8080, authentik.nix).
        # The arr apps use http://qbittorrent:8080 on the arr network.
        "127.0.0.1:${toString (backendPort 8080)}:8080"
        # Control server, for Homepage's widget. Only GET /v1/publicip/ip is
        # open (gluetunAuth); containers on other docker networks reach it at
        # alpha:8000 (docker forwards those without the host firewall).
        "${dockerBridge}:8000:8000"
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
        # No FIREWALL_OUTBOUND_SUBNETS: everything but the VPN and the arr
        # network stays blocked. Browsers never reach Gluetun directly; nginx
        # and the port proxy connect from the arr network's gateway, which
        # Gluetun allows as its own subnet.
        HTTP_CONTROL_SERVER_LOG = "off";
      };
      extraOptions = [
        "--network=${network}"
        # qBittorrent shares this container's network stack.
        "--network-alias=qbittorrent"
        "--cap-add=NET_ADMIN"
        "--device=/dev/net/tun:/dev/net/tun"
      ];
    };

    qbittorrent = {
      image = "lscr.io/linuxserver/qbittorrent:5.3.2_v2.1.3-ls496@sha256:9bcd82a33cb07a1e22b132f3cc68bb3ac999442da8bed17728d5cf1f4b3eb5af";
      volumes = [
        "/srv/qbittorrent:/config"
        "/srv/data:/data"
      ];
      environment = commonEnv // {
        WEBUI_PORT = "8080";
      };
      dependsOn = [ "gluetun" ];
      extraOptions = [
        "--network=container:gluetun"
        "--cap-drop=NET_RAW"
      ];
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
      image = "ghcr.io/seerr-team/seerr:v3.5.2@sha256:aadee014b40e28cf9aa4928bc9d1183a6eb08f8c44d543cddc9efdcb16549be2";
      # Host loopback only; browsers use http://alpha:5055 over the tailnet,
      # served by nginx (authentik.nix).
      ports = [ "127.0.0.1:${toString (backendPort 5055)}:5055" ];
      volumes = [
        "/srv/seerr:/app/config"
      ];
      environment = {
        TZ = tz;
      };
      extraOptions = networkOptions ++ [
        "--init"
        # Jellyfin, which publishes on the docker bridge (jellyfin.nix).
        "--add-host=alpha:host-gateway"
      ];
    };

    # Prowlarr's only client, at http://flaresolverr:8191. Not published: it
    # fetches any URL it's given, without auth.
    flaresolverr = {
      image = "ghcr.io/flaresolverr/flaresolverr:v3.5.2@sha256:c80ae007ce2ccdcd217a12426e4f039ef763ff90738c808d38810c3e59323767";
      environment = {
        LOG_LEVEL = "info";
        LOG_HTML = "false";
        TZ = tz;
      };
      extraOptions = networkOptions;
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
}
