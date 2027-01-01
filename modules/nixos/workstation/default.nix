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
    ./mount-alpha-data.nix
    ./mount-beta-data.nix
    ./secrets.nix
  ];

  # video: brightnessctl; networkmanager: NM control
  users.users.${username}.extraGroups = [
    "video"
    "networkmanager"
  ];

  # `nh os switch` without a path; the repo is only cloned on workstations.
  programs.nh.flake = "/home/${username}/Dev/other/nixos";

  # sops CLI on workstations (homelab nodes use /var/lib/sops-nix/key.txt).
  environment.sessionVariables.SOPS_AGE_KEY_FILE = "/home/${username}/.config/sops/age/keys.txt";
}
