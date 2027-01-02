# Workstation role bundle (mkWorkstationHost): desktop, theming, GUI apps.
{ username, ... }:
{
  imports = [
    ./stylix.nix
    ./desktop.nix
    ./thunar.nix
    ./networking.nix
    ./privacy.nix
    ./system-apps.nix
    ./steam.nix
    ./wine.nix
    ./kvm.nix
    ./localsend.nix
    ./apfs.nix
    ./jellyfin.nix
    ./vpn
    ./mount-beta-data.nix
    ./secrets.nix
  ];

  # video: brightnessctl; networkmanager: NM control
  users.users.${username}.extraGroups = [
    "video"
    "networkmanager"
  ];

  # alpha's SSH host key. `reimage` restores it from alpha_ssh_host_ed25519_key
  # in secrets/homelab.yaml, so it only changes if that secret does.
  programs.ssh.knownHosts.alpha.publicKey =
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHTQGZ4PhTWct6ybaXcG+1WRzu39P+g6PFB4qGYnIHJ7";

  # `nh os switch` without a path; the repo is only cloned on workstations.
  programs.nh.flake = "/home/${username}/Dev/other/nixos";

  # sops CLI on workstations (homelab nodes use /var/lib/sops-nix/key.txt).
  environment.sessionVariables.SOPS_AGE_KEY_FILE = "/home/${username}/.config/sops/age/keys.txt";
}
