{
  pkgs,
  lib,
  config,
  ...
}:
let
  # Portainer keeps its settings in its database, so portainer-settings pushes
  # them through its API on every start, logged in as the local admin.
  adminUser = "admin";
  adminPasswordFile = config.sops.secrets."portainer_admin_password".path;
  clientSecretFile = config.sops.secrets."portainer_oauth_client_secret".path;
  # Authentik users made Portainer admins. Portainer CE can't take roles from
  # OAuth, so they're created up front; their first OAuth login matches by name.
  admins = [ "akadmin" ];

  # Published on host loopback at the same port nginx serves it on (authentik.nix).
  port = 9443;
  backend = config.homelab.backendPort port; # published on host loopback
  api = "http://127.0.0.1:${toString backend}/api";
  # Login through Authentik's OAuth provider (authentik.nix). The browser opens
  # the authorize/logout URLs; Portainer itself calls token/userinfo from its
  # container, where the host is host.docker.internal.
  authentikBrowser = "http://alpha:9090/application/o";
  authentikInternal = "http://host.docker.internal:9090/application/o";
  oauthSettings = {
    AuthenticationMethod = 3; # OAuth
    OAuthSettings = {
      ClientID = "portainer";
      AuthorizationURI = "${authentikBrowser}/authorize/";
      AccessTokenURI = "${authentikInternal}/token/";
      ResourceURI = "${authentikInternal}/userinfo/";
      RedirectURI = "http://alpha:9443/";
      LogoutURI = "${authentikBrowser}/portainer-oauth/end-session/";
      UserIdentifier = "preferred_username";
      Scopes = "openid profile email";
      OAuthAutoCreateUsers = true;
      SSO = true; # reuse the Authentik session instead of prompting again
      DefaultTeamID = 0;
    };
  };
  settingsJson = pkgs.writeText "portainer-settings.json" (builtins.toJSON oauthSettings);
in
{
  sops.secrets = {
    # Portainer's local `admin` password: used to apply settings through the
    # API, and to create the admin on a fresh install.
    "portainer_admin_password" = {
      sopsFile = ../../../../secrets/homelab.yaml;
      mode = "0400";
    };
    # OAuth client secret shared by Authentik's Portainer provider and
    # Portainer's OAuth settings.
    "portainer_oauth_client_secret" = {
      sopsFile = ../../../../secrets/homelab.yaml;
      mode = "0400";
    };
  };

  virtualisation.oci-containers.backend = "docker";
  virtualisation.oci-containers.containers.portainer = {
    image = "portainer/portainer-ce:2.45.6@sha256:5f54937b7cd8db38d917f529153ad77bdd79752fc6beef9b34b45c6ef305ab9f";
    # Host loopback only; browsers use :9443 through Authentik (authentik.nix).
    # Plain HTTP: over HTTPS Portainer marks its session cookie Secure, which
    # the browser drops on the http:// ingress, so logins wouldn't stick.
    ports = [ "127.0.0.1:${toString backend}:9000" ];
    volumes = [
      "/var/run/docker.sock:/var/run/docker.sock"
      "/srv/portainer:/data"
      "${adminPasswordFile}:/run/admin-password:ro"
    ];
    # Sets the admin password on a fresh install (ignored once an admin exists).
    cmd = [
      "--admin-password-file"
      "/run/admin-password"
    ];
    # Portainer's OAuth token/userinfo calls go to Authentik on the host (:9090).
    extraOptions = [ "--add-host=host.docker.internal:host-gateway" ];
  };

  systemd.services.portainer-settings = {
    description = "Apply Portainer OAuth settings and admin users";
    after = [ "docker-portainer.service" ];
    requires = [ "docker-portainer.service" ];
    partOf = [ "docker-portainer.service" ];
    wantedBy = [ "docker-portainer.service" ];
    serviceConfig.Type = "oneshot";
    path = [
      pkgs.curl
      pkgs.jq
    ];
    script = ''
      curl() { command curl -sS --fail-with-body --max-time 10 "$@"; }
      for _ in $(seq 30); do curl -o /dev/null ${api}/system/status && break; sleep 2; done

      jwt=$(jq -n --arg u ${adminUser} --rawfile p ${adminPasswordFile} \
          '{username: $u, password: ($p | rtrimstr("\n"))}' \
        | curl -H 'Content-Type: application/json' -d @- ${api}/auth | jq -r .jwt)
      auth="Authorization: Bearer $jwt"

      jq --rawfile s ${clientSecretFile} '.OAuthSettings.ClientSecret = ($s | rtrimstr("\n"))' ${settingsJson} \
        | curl -o /dev/null -X PUT -H "$auth" -H 'Content-Type: application/json' -d @- ${api}/settings
      echo "OAuth settings applied"

      for name in ${lib.escapeShellArgs admins}; do
        id=$(curl -H "$auth" ${api}/users | jq --arg n "$name" '.[] | select(.Username == $n) | .Id')
        if [ -z "$id" ]; then
          # No password: in OAuth mode Portainer only creates OAuth users.
          jq -n --arg n "$name" '{username: $n, role: 1}' \
            | curl -o /dev/null -H "$auth" -H 'Content-Type: application/json' -d @- ${api}/users
          echo "created admin $name"
        else
          curl -o /dev/null -X PUT -H "$auth" -H 'Content-Type: application/json' \
            -d '{"role": 1}' ${api}/users/"$id"
          echo "ensured $name is admin"
        fi
      done
    '';
  };

  systemd.tmpfiles.rules = [
    "d /srv/portainer 0755 root root -"
  ];
}
