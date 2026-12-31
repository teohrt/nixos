# Workstation-only secrets (secrets/workstation.yaml). Homelab nodes have no
# recipient on this file, so they can't decrypt it.
{ username, ... }:
let
  sshKey = name: {
    sopsFile = ../../../secrets/workstation.yaml;
    owner = username;
    group = "users";
    mode = "0600";
    path = "/home/${username}/.ssh/${name}";
  };
in
{
  sops.secrets = {
    "personal_github_ssh_private_key" = sshKey "personal_github_ed25519";
    "work_github_ssh_private_key" = sshKey "work_github_ed25519";
    # Authorized for trace on every host and for root on homelab nodes
    # (deploy-rs, mount-alpha-data). Workstation-only so that a compromised
    # homelab node can't SSH into the laptops.
    "tailscale_ssh_private_key" = sshKey "tailscale_ed25519";
  };
}
