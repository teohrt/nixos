{ pkgs, username, ... }:
{
  environment.systemPackages = [ pkgs.sops ];

  sops = {
    defaultSopsFile = ../../../secrets/secrets.yaml;
    age.keyFile = "/home/${username}/.config/sops/age/keys.txt";

    secrets = {
      "personal_github_ssh_private_key" = {
        owner = username;
        group = "users";
        mode = "0600";
        path = "/home/${username}/.ssh/personal_github_ed25519";
      };

      "work_github_ssh_private_key" = {
        owner = username;
        group = "users";
        mode = "0600";
        path = "/home/${username}/.ssh/work_github_ed25519";
      };

      # Two-line file: first line = username, second line = password.
      # Credentials from https://www.expressvpn.com/setup#manual (OpenVPN tab).
      "expressvpn_credentials" = {
        mode = "0400";
      };

      "tailscale_auth_key" = { };

      "zach_nas_smb_credentials" = {
        mode = "0400";
      };

      "zach_nas_smb_device" = {
        mode = "0400";
      };

      "tailscale_ssh_private_key" = {
        owner = username;
        group = "users";
        mode = "0600";
        path = "/home/${username}/.ssh/tailscale_ed25519";
      };

      "immich_db_password" = {
        mode = "0400";
      };

      "authentik_secret_key" = {
        mode = "0400";
      };

      "authentik_db_password" = {
        mode = "0400";
      };

      "authentik_bootstrap_password" = {
        mode = "0400";
      };

      # Portainer's local `admin` password: portainer.nix uses it to apply
      # settings through the API, and to create the admin on a fresh install.
      "portainer_admin_password" = {
        mode = "0400";
      };

      # OAuth client secret shared by Authentik's Portainer provider and
      # Portainer's OAuth settings (applied by portainer.nix).
      "portainer_oauth_client_secret" = {
        mode = "0400";
      };

      "romm_db_password" = {
        mode = "0400";
      };

      "romm_db_root_password" = {
        mode = "0400";
      };

      # Signs RomM's session tokens.
      "romm_auth_secret_key" = {
        mode = "0400";
      };
    };
  };
}
