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

      # qBittorrent WebUI password (user `root`). Applied to qBittorrent on start
      # (arr.nix) and sent by the Authentik proxy after login (authentik.nix).
      "qbittorrent_password" = {
        mode = "0400";
      };
    };
  };
}
