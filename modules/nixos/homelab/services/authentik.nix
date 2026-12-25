{
  pkgs,
  lib,
  config,
  ...
}:
let
  network = "authentik";
  image = "ghcr.io/goauthentik/server:2026.11.1@sha256:14657b22a2a406c7f33bf4884c6bef5ae69ac328fd9e8df183adccd9b28f1c9d";
  uiPort = 9090;

  # Browser-facing hostname, used for the URLs Authentik redirects to.
  publicHost = "alpha";
  # nginx listens on every address; the firewall keeps it tailnet-only
  # (tailscale0 is the only trusted interface, tailscale.nix). Apps publish
  # on backendPort <port> (homelab/options.nix), so nginx can have <port>.
  listenAll = port: [
    {
      addr = "0.0.0.0";
      inherit port;
    }
  ];
  inherit (config.homelab) backendPort;
  # docker0 gateway (homelab/options.nix): Portainer's OAuth calls reach Authentik
  # here, and Jellyfin publishes here for Seerr.
  bridge = config.homelab.dockerBridge;
  # authentik-server publishes its HTTP port on loopback for host nginx.
  authentikUpstream = "http://127.0.0.1:9000";

  # Group allowed into every protected app (Authentik creates it).
  adminGroup = "authentik Admins";

  # A service behind Authentik forward auth. Browse to http://alpha:<port>;
  # nginx listens there and proxies to backendPort <port> on host loopback,
  # where the app publishes it (arr.nix etc.), out of every container's
  # reach. The attr name is the Authentik slug and the
  # dashboard-icons name.
  #   extraConfig - extra nginx directives for the proxied `location /`
  app = name: port: {
    inherit name port;
    upstream = "http://127.0.0.1:${toString (backendPort port)}";
    extraConfig = "";
  };

  services = {
    # Their own login is skipped for nginx and the arr network (arr.nix).
    sonarr = app "Sonarr" 8989;
    radarr = app "Radarr" 7878;
    prowlarr = app "Prowlarr" 9696;
    # No qBittorrent login for the arr subnet, nginx included (arr.nix).
    qbittorrent = app "qBittorrent" 8080;
    # File Browser logs in whoever this header names, creating the user on
    # first visit. Everyone Authentik lets in is a File Browser admin.
    filebrowser = app "File Browser" 8082 // {
      extraConfig = ''
        auth_request_set $authentik_username $upstream_http_x_authentik_username;
        proxy_set_header X-Authentik-Username $authentik_username;
        proxy_set_header X-Filebrowser-Role admin;
      '';
    };
    # xyOps logs in whoever these headers name (sso.json in xyops.nix),
    # creating the user on first visit. Job progress streams over SSE.
    xyops = app "xyOps" 5522 // {
      extraConfig = ''
        auth_request_set $authentik_username $upstream_http_x_authentik_username;
        auth_request_set $authentik_name $upstream_http_x_authentik_name;
        auth_request_set $authentik_email $upstream_http_x_authentik_email;
        auth_request_set $authentik_groups $upstream_http_x_authentik_groups;
        proxy_set_header X-Authentik-Username $authentik_username;
        proxy_set_header X-Authentik-Name $authentik_name;
        proxy_set_header X-Authentik-Email $authentik_email;
        proxy_set_header X-Authentik-Groups $authentik_groups;
        proxy_buffering off;
      '';
    };
    # Portainer CE has no proxy-header login; it also signs in over OAuth
    # (below). portainer.nix publishes its HTTP port on loopback.
    portainer = app "Portainer" 9443;
  };

  # Tailnet-only services *without* forward auth: apps with no admin powers
  # or with their own login. Same shape as `app`, minus the Authentik slug.
  open = port: {
    inherit port;
    upstream = "http://127.0.0.1:${toString (backendPort port)}";
    extraConfig = "";
  };

  openServices = {
    homepage = open 3000;
    seerr = open 5055;
    # Published on the docker bridge only, which Seerr uses too (jellyfin.nix).
    jellyfin = open 8096 // {
      upstream = "http://${bridge}:${toString (backendPort 8096)}";
      extraConfig = "proxy_buffering off;";
    };
    immich = open 2283 // {
      extraConfig = ''
        client_max_body_size 50000M;
        proxy_read_timeout 600s;
        proxy_send_timeout 600s;
        send_timeout 600s;
      '';
    };
    # ROM and save uploads.
    romm = open 8085 // {
      extraConfig = "client_max_body_size 0;";
    };
  };

  ports = lib.mapAttrsToList (_: svc: svc.port) (services // openServices);

  # --- Authentik blueprint: one provider + application per service ---------

  # Values are emitted via toJSON (JSON strings are valid YAML) so names with
  # `:` or `#` can't break the document.
  q = builtins.toJSON;

  blueprintEntries = lib.concatStrings (
    lib.mapAttrsToList (key: svc: ''
      - model: authentik_providers_proxy.proxyprovider
        id: ${key}-provider
        identifiers:
          name: ${q key}
        attrs:
          authorization_flow: !Find [authentik_flows.flow, [slug, default-provider-authorization-implicit-consent]]
          invalidation_flow: !Find [authentik_flows.flow, [slug, default-provider-invalidation-flow]]
          mode: forward_single
          external_host: ${q "http://${publicHost}:${toString svc.port}"}
      - model: authentik_core.application
        id: ${key}-app
        identifiers:
          slug: ${q key}
        attrs:
          name: ${q svc.name}
          provider: !KeyOf ${key}-provider
          meta_icon: ${q "https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/svg/${key}.svg"}
      - model: authentik_policies.policybinding
        identifiers:
          target: !KeyOf ${key}-app
          order: 0
        attrs:
          group: !Find [authentik_core.group, [name, ${q adminGroup}]]
    '') services
  );

  # Portainer CE can't take a proxy-header login, so it also signs in with
  # Authentik over OAuth (portainer.nix applies Portainer's side on every start).
  # The app is hidden from the dashboard; the forward-auth tile opens Portainer.
  portainerUrl = "http://${publicHost}:${toString services.portainer.port}/";
  portainerOAuth = ''
    - model: authentik_providers_oauth2.oauth2provider
      id: portainer-oauth-provider
      identifiers:
        name: portainer-oauth
      attrs:
        authorization_flow: !Find [authentik_flows.flow, [slug, default-provider-authorization-implicit-consent]]
        invalidation_flow: !Find [authentik_flows.flow, [slug, default-provider-invalidation-flow]]
        client_type: confidential
        # Since 2026.x a provider only allows the grant types listed here;
        # one made by a blueprint without them allows none.
        grant_types: [authorization_code]
        client_id: portainer
        client_secret: !Env PORTAINER_OAUTH_CLIENT_SECRET
        redirect_uris:
          - matching_mode: strict
            url: ${q portainerUrl}
        signing_key: !Find [authentik_crypto.certificatekeypair, [name, "authentik Self-signed Certificate"]]
        property_mappings:
          - !Find [authentik_providers_oauth2.scopemapping, [managed, goauthentik.io/providers/oauth2/scope-openid]]
          - !Find [authentik_providers_oauth2.scopemapping, [managed, goauthentik.io/providers/oauth2/scope-email]]
          - !Find [authentik_providers_oauth2.scopemapping, [managed, goauthentik.io/providers/oauth2/scope-profile]]
    - model: authentik_core.application
      id: portainer-oauth-app
      identifiers:
        slug: portainer-oauth
      attrs:
        name: Portainer (OAuth)
        provider: !KeyOf portainer-oauth-provider
        meta_launch_url: blank://blank
    - model: authentik_policies.policybinding
      identifiers:
        target: !KeyOf portainer-oauth-app
        order: 0
      attrs:
        group: !Find [authentik_core.group, [name, ${q adminGroup}]]
  '';

  # On a fresh database Authentik applies every blueprint at once, and the
  # !Find lookups above fail if the built-in blueprint that creates their
  # target hasn't run yet; a failed blueprint isn't retried until its file
  # changes. These entries apply those blueprints first. (The self-signed
  # certificate and the embedded outpost come from Authentik's startup code,
  # not blueprints.)
  blueprintDependencies =
    lib.concatMapStrings
      (path: ''
        - model: authentik_blueprints.metaapplyblueprint
          attrs:
            identifiers:
              path: ${path}
            required: true
      '')
      [
        "default/flow-default-provider-authorization-implicit-consent.yaml"
        "default/flow-default-provider-invalidation.yaml"
        "system/providers-oauth2.yaml"
      ];

  blueprint = pkgs.writeText "homelab-blueprint.yaml" ''
    version: 1
    metadata:
      name: Homelab forward auth
    entries:
    ${blueprintDependencies}
    - model: authentik_core.group
      state: created
      identifiers:
        name: ${q adminGroup}
    ${blueprintEntries}
    ${portainerOAuth}
    - model: authentik_outposts.outpost
      identifiers:
        managed: goauthentik.io/outposts/embedded
      attrs:
        config:
          authentik_host: ${q "http://${publicHost}:${toString uiPort}"}
        providers:
    ${lib.concatMapStrings (key: "      - !KeyOf ${key}-provider\n") (lib.attrNames services)}
  '';

  # --- nginx: Authentik UI + one vhost per service --------------------------

  protectedVhost =
    svc:
    let
      origin = "${publicHost}:${toString svc.port}";
    in
    {
      listen = listenAll svc.port;
      locations = {
        "/outpost.goauthentik.io" = {
          proxyPass = "${authentikUpstream}/outpost.goauthentik.io";
          # The outpost picks the app from Host/X-Original-URL. Pin them to
          # this vhost's address: passing the client's Host through would let
          # a session for app A be presented on app B's port.
          extraConfig = ''
            proxy_set_header Host ${origin};
            proxy_set_header X-Original-URL http://${origin}$request_uri;
            proxy_pass_request_body off;
            proxy_set_header Content-Length "";
          '';
        };
        "@goauthentik_proxy_signin".extraConfig = ''
          internal;
          add_header Set-Cookie $auth_cookie;
          return 302 http://${origin}/outpost.goauthentik.io/start?rd=$request_uri;
        '';
        "/" = {
          proxyPass = svc.upstream;
          proxyWebsockets = true;
          extraConfig = ''
            auth_request /outpost.goauthentik.io/auth/nginx;
            error_page 401 = @goauthentik_proxy_signin;
            auth_request_set $auth_cookie $upstream_http_set_cookie;
            add_header Set-Cookie $auth_cookie;
            # The browser's host and port, so apps build correct redirects and
            # their same-origin checks (qBittorrent's) see the address in use.
            proxy_set_header Host $host:$server_port;
            ${svc.extraConfig}
          '';
        };
      };
    };

  openVhost = svc: {
    listen = listenAll svc.port;
    locations."/" = {
      proxyPass = svc.upstream;
      proxyWebsockets = true;
      extraConfig = ''
        proxy_set_header Host $host:$server_port;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        ${svc.extraConfig}
      '';
    };
  };

  # --- containers ----------------------------------------------------------

  envFile = config.sops.templates."authentik.env".path;

  authentik = cmd: {
    inherit image cmd;
    environment = {
      AUTHENTIK_POSTGRESQL__HOST = "authentik-postgres";
      AUTHENTIK_POSTGRESQL__USER = "authentik";
      AUTHENTIK_POSTGRESQL__NAME = "authentik";
      # Required from 2026.11: a fresh install won't start without it, and
      # an upgrade fills the Base URL setting from it.
      AUTHENTIK_WEB__BASE_URL = "http://${publicHost}:${toString uiPort}";
    };
    environmentFiles = [ envFile ];
    volumes = [
      "/srv/authentik/media:/media"
      "${blueprint}:/blueprints/custom/homelab.yaml:ro"
    ];
    dependsOn = [ "authentik-postgres" ];
    extraOptions = [ "--network=${network}" ];
  };
in
{
  sops = {
    secrets = {
      "authentik_secret_key" = {
        sopsFile = ../../../../secrets/homelab.yaml;
        mode = "0400";
      };
      "authentik_db_password" = {
        sopsFile = ../../../../secrets/homelab.yaml;
        mode = "0400";
      };
      "authentik_bootstrap_password" = {
        sopsFile = ../../../../secrets/homelab.yaml;
        mode = "0400";
      };
    };

    templates."authentik.env".content = ''
      AUTHENTIK_SECRET_KEY=${config.sops.placeholder."authentik_secret_key"}
      AUTHENTIK_POSTGRESQL__PASSWORD=${config.sops.placeholder."authentik_db_password"}
      POSTGRES_PASSWORD=${config.sops.placeholder."authentik_db_password"}
      AUTHENTIK_BOOTSTRAP_PASSWORD=${config.sops.placeholder."authentik_bootstrap_password"}
      AUTHENTIK_BOOTSTRAP_EMAIL=teohrt18@gmail.com
      PORTAINER_OAUTH_CLIENT_SECRET=${config.sops.placeholder."portainer_oauth_client_secret"}
    '';
  };

  assertions = [
    {
      assertion = lib.allUnique ([ uiPort ] ++ ports ++ map backendPort ports);
      message = "authentik.nix: service ports and their backend ports must be unique and differ from uiPort (${toString uiPort}).";
    }
  ];

  virtualisation.oci-containers.backend = "docker";

  virtualisation.oci-containers.containers = {
    authentik-server = authentik [ "server" ] // {
      ports = [ "127.0.0.1:9000:9000" ]; # host nginx only
    };
    authentik-worker = authentik [ "worker" ];

    authentik-postgres = {
      image = "docker.io/library/postgres:16.16-alpine@sha256:e7642ac3e515e24afb33f63eb6a21f3326e4c0ae6110129f5ef206ee48502c93";
      environment = {
        POSTGRES_USER = "authentik";
        POSTGRES_DB = "authentik";
      };
      environmentFiles = [ envFile ];
      volumes = [ "/srv/authentik/postgres:/var/lib/postgresql/data" ];
      extraOptions = [ "--network=${network}" ];
    };
  };

  systemd.services = lib.mkMerge [
    {
      # oci-containers can't create networks; make sure it exists before any container starts.
      init-authentik-network = {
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
    }
    (lib.genAttrs
      (map (c: "docker-authentik-${c}") [
        "server"
        "worker"
        "postgres"
      ])
      (_: {
        after = [ "init-authentik-network.service" ];
        requires = [ "init-authentik-network.service" ];
      })
    )
  ];

  services.nginx = {
    enable = true;
    # Authentik's auth response headers can exceed nginx's default buffer.
    appendHttpConfig = ''
      proxy_buffers 8 16k;
      proxy_buffer_size 32k;
    '';
    virtualHosts = {
      # Tailnet for browsers, docker bridge for Portainer's OAuth token and
      # userinfo calls (portainer.nix; firewall rule below). Not the LAN.
      authentik = {
        listen = listenAll uiPort;
        locations."/" = {
          proxyPass = authentikUpstream;
          proxyWebsockets = true;
          extraConfig = ''
            proxy_set_header Host $host:$server_port;
            proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
          '';
        };
      };
    }
    // lib.mapAttrs (_: protectedVhost) services
    // lib.mapAttrs (_: openVhost) openServices;
  };

  # No allowedTCPPorts: tailscale0 is a trusted interface (tailscale.nix), so
  # the vhosts answer there and nowhere else. The one exception is Portainer
  # (default bridge) reaching the Authentik UI on docker0.
  networking.firewall.interfaces.docker0.allowedTCPPorts = [ uiPort ];

  systemd.tmpfiles.rules = [
    "d /srv/authentik/postgres 0755 root root -"
    "d /srv/authentik/media 0755 root root -"
  ];
}
