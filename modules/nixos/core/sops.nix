# sops-nix: secrets every host needs. Role- and service-specific secrets are
# declared next to the module that uses them, with an explicit sopsFile:
#   secrets/common.yaml       every host (this file's default)
#   secrets/workstation.yaml  workstations only (modules/nixos/workstation)
#   secrets/homelab.yaml      homelab nodes (modules/nixos/homelab/services)
# Recipients per file are in .sops.yaml; see docs/secrets.md.
{ pkgs, username, ... }:
{
  environment.systemPackages = [ pkgs.sops ];

  sops = {
    defaultSopsFile = ../../../secrets/common.yaml;
    # Workstations: their own age key. Homelab nodes override this with the
    # homelab key at /var/lib/sops-nix/key.txt (modules/nixos/homelab).
    age.keyFile = "/home/${username}/.config/sops/age/keys.txt";

    secrets = {
      "tailscale_auth_key" = { };

      # Two-line file: first line = username, second line = password.
      # Credentials from https://www.expressvpn.com/setup#manual (OpenVPN tab).
      # Used by workstation/vpn and homelab/services/arr.nix (Gluetun).
      "expressvpn_credentials" = {
        mode = "0400";
      };
    };
  };
}
