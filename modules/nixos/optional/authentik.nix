{
  pkgs,
  lib,
  config,
  ...
}:
let
  network = "authentik";
  image = "ghcr.io/goauthentik/server:2025.12";
  uiPort = 9090;

  # Browser-facing hostname, used for the URLs Authentik redirects to.
  publicHost = "alpha";
  # alpha's tailscale IP (what `alpha` resolves to for browsers). Protected
  # ports bind only here, so only ingress goes through Authentik.
  ingressIP = "100.105.249.43";
  # Inside the nginx container, the docker host is `host.docker.internal`
  # (--add-host=...:host-gateway, i.e. the docker0 bridge IP 172.17.0.1).
  dockerHost = "host.docker.internal";

  # Sonarr/Radarr/Prowlarr: published on the bridge in arr.nix, which also turns
  # their own login off (External), so Authentik is the only login.
  arr = name: port: {
    inherit name port;
    icon = lib.toLower name;
    upstream = "http://${dockerHost}:${toString port}";
  };

  # Services behind Authentik forward auth. Browse to http://alpha:<port>.
  #   port        - port nginx listens on (on ingressIP); can equal the
  #                 service's own port if the service publishes only on
  #                 the docker bridge (172.17.0.1)
  #   upstream    - URL nginx proxies to
  #   name        - display name in Authentik (defaults to the attr name)
  #   group       - Authentik group allowed in (created if missing; defaults
  #                 to "authentik Admins", so nothing is open by default)
  #   extraConfig - extra nginx directives for the proxied `location /`
  #   icon        - dashboard-icons name (https://github.com/homarr-labs/dashboard-icons)
  #                 shown in Authentik's app list (null = Authentik's default)
  protected = {
    sonarr = arr "Sonarr" 8989;
    radarr = arr "Radarr" 7878;
    prowlarr = arr "Prowlarr" 9696;
    # filebrowser.nix publishes it on the bridge with proxy auth: it logs in
    # whoever this header names, creating the user on first visit.
    filebrowser = {
      name = "File Browser";
      icon = "filebrowser";
      port = 8082;
      upstream = "http://${dockerHost}:8082";
      # Everyone Authentik lets in (the group above) is a File Browser admin.
      extraConfig = ''
        auth_request_set $authentik_username $upstream_http_x_authentik_username;
        proxy_set_header X-Authentik-Username $authentik_username;
        proxy_set_header X-Filebrowser-Role admin;
      '';
    };
    # portainer.nix publishes it on the bridge. Portainer CE has no proxy-header
    # login, so its own login page remains.
    portainer = {
      name = "Portainer";
      icon = "portainer";
      port = 9443;
      upstream = "http://${dockerHost}:9000"; # portainer.nix publishes its HTTP port on the bridge
      extraConfig = ''
        proxy_set_header Host $http_host;
      '';
    };
    qbittorrent = {
      name = "qBittorrent";
      icon = "qbittorrent";
      port = 8080;
      upstream = "http://${dockerHost}:8080"; # gluetun publishes it on the bridge (arr.nix)
      # qBittorrent rejects (401) requests whose Referer/Origin port differs
      # from its own (the browser sends :<ingress port>), so drop them.
      extraConfig = ''
        proxy_set_header Referer "";
        proxy_set_header Origin "";
      '';
    };
  };

  services = lib.mapAttrs (
    key: svc:
    {
      name = key;
      group = "authentik Admins";
      extraConfig = "";
      icon = null;
    }
    // svc
  ) protected;

  ports = lib.mapAttrsToList (_: svc: svc.port) services;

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
          ${lib.optionalString (
            svc.icon != null
          ) "meta_icon: ${q "https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/svg/${svc.icon}.svg"}"}
      - model: authentik_core.group
        state: created
        identifiers:
          name: ${q svc.group}
      - model: authentik_policies.policybinding
        identifiers:
          target: !KeyOf ${key}-app
          order: 0
        attrs:
          group: !Find [authentik_core.group, [name, ${q svc.group}]]
    '') services
  );

  # Portainer CE can't take a proxy-header login, so it also signs in with
  # Authentik over OAuth (configured once in Portainer, see docs/homelab.md).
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
        group: !Find [authentik_core.group, [name, ${q services.portainer.group}]]
  '';

  blueprint = pkgs.writeText "homelab-blueprint.yaml" ''
    version: 1
    metadata:
      name: Homelab forward auth
    entries:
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

  # --- nginx: Authentik UI + one forward-auth server block per service -----

  serverBlock = svc: ''
    server {
        listen ${toString svc.port};

        # Authentik's auth response headers can exceed nginx's default buffer.
        proxy_buffers 8 16k;
        proxy_buffer_size 32k;

        location /outpost.goauthentik.io {
            proxy_pass http://authentik-server:9000/outpost.goauthentik.io;
            # The outpost picks the app from Host/X-Original-URL. Pin them to
            # this block's address: passing the client's Host through would let
            # a session for app A be presented on app B's port.
            proxy_set_header Host ${publicHost}:${toString svc.port};
            proxy_set_header X-Original-URL http://${publicHost}:${toString svc.port}$request_uri;
            proxy_pass_request_body off;
            proxy_set_header Content-Length "";
        }

        location @goauthentik_proxy_signin {
            internal;
            add_header Set-Cookie $auth_cookie;
            return 302 http://${publicHost}:${toString svc.port}/outpost.goauthentik.io/start?rd=$request_uri;
        }

        location / {
            auth_request /outpost.goauthentik.io/auth/nginx;
            error_page 401 = @goauthentik_proxy_signin;
            auth_request_set $auth_cookie $upstream_http_set_cookie;
            add_header Set-Cookie $auth_cookie;

            proxy_pass ${svc.upstream};
            proxy_http_version 1.1;
            proxy_set_header Upgrade $http_upgrade;
            proxy_set_header Connection $connection_upgrade;
            ${svc.extraConfig}
        }
    }
  '';

  nginxConf = pkgs.writeText "nginx.conf" ''
    events {}

    http {
        map $http_upgrade $connection_upgrade {
            default upgrade;
            "" "";
        }

        server {
            listen ${toString uiPort};

            location / {
                proxy_pass http://authentik-server:9000;
                proxy_http_version 1.1;
                proxy_set_header Host $http_host;
                proxy_set_header Upgrade $http_upgrade;
                proxy_set_header Connection $connection_upgrade;
                proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
            }
        }

        ${lib.concatMapStrings serverBlock (lib.attrValues services)}
    }
  '';

  # --- containers ----------------------------------------------------------

  envFile = config.sops.templates."authentik.env".path;

  authentik = cmd: {
    inherit image cmd;
    environment = {
      AUTHENTIK_POSTGRESQL__HOST = "authentik-postgres";
      AUTHENTIK_POSTGRESQL__USER = "authentik";
      AUTHENTIK_POSTGRESQL__NAME = "authentik";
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
  sops.templates."authentik.env".content = ''
    AUTHENTIK_SECRET_KEY=${config.sops.placeholder."authentik_secret_key"}
    AUTHENTIK_POSTGRESQL__PASSWORD=${config.sops.placeholder."authentik_db_password"}
    POSTGRES_PASSWORD=${config.sops.placeholder."authentik_db_password"}
    AUTHENTIK_BOOTSTRAP_PASSWORD=${config.sops.placeholder."authentik_bootstrap_password"}
    AUTHENTIK_BOOTSTRAP_EMAIL=teohrt18@gmail.com
    PORTAINER_OAUTH_CLIENT_SECRET=${config.sops.placeholder."portainer_oauth_client_secret"}
  '';

  assertions = [
    {
      assertion = lib.allUnique ([ uiPort ] ++ ports);
      message = "authentik.nix: protected service ports must be unique and differ from uiPort (${toString uiPort}).";
    }
  ];

  virtualisation.oci-containers.backend = "docker";

  virtualisation.oci-containers.containers = {
    authentik-server = authentik [ "server" ];
    authentik-worker = authentik [ "worker" ];

    authentik-postgres = {
      image = "docker.io/library/postgres:16-alpine";
      environment = {
        POSTGRES_USER = "authentik";
        POSTGRES_DB = "authentik";
      };
      environmentFiles = [ envFile ];
      volumes = [ "/srv/authentik/postgres:/var/lib/postgresql/data" ];
      extraOptions = [ "--network=${network}" ];
    };

    authentik-nginx = {
      image = "docker.io/library/nginx:alpine";
      ports = [
        "${toString uiPort}:${toString uiPort}"
      ]
      ++ map (p: "${ingressIP}:${toString p}:${toString p}") ports;
      volumes = [ "${nginxConf}:/etc/nginx/nginx.conf:ro" ];
      dependsOn = [ "authentik-server" ];
      extraOptions = [
        "--network=${network}"
        "--add-host=${dockerHost}:host-gateway"
      ];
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
        "nginx"
      ])
      (_: {
        after = [ "init-authentik-network.service" ];
        requires = [ "init-authentik-network.service" ];
      })
    )
  ];

  # Lets docker bind ingressIP even if tailscale hasn't assigned it yet at boot.
  boot.kernel.sysctl."net.ipv4.ip_nonlocal_bind" = 1;

  networking.firewall.allowedTCPPorts = [ uiPort ] ++ ports;

  systemd.tmpfiles.rules = [
    "d /srv/authentik/postgres 0755 root root -"
    "d /srv/authentik/media 0755 root root -"
  ];
}
