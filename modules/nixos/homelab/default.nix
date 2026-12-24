# Homelab role bundle (mkHomelabHost): headless server, disko layout, root SSH
# for deploy-rs. Services are imported per node from ./services.
{
  config,
  lib,
  inputs,
  username,
  ...
}:
{
  imports = [
    inputs.disko.nixosModules.disko
    ./disko.nix
    ./options.nix
  ];

  users.users = {
    # Written by `reimage` (nixos-anywhere --extra-files).
    root.hashedPasswordFile = "/etc/initial-password-hash";
    ${username}.hashedPasswordFile = "/etc/initial-password-hash";

    # deploy-rs logs in as root with the same key(s) as the main user.
    root.openssh.authorizedKeys.keys = config.users.users.${username}.openssh.authorizedKeys.keys;
  };

  services.openssh.settings.PermitRootLogin = lib.mkForce "prohibit-password";

  # The homelab age key, written by `reimage`. Root-only; it can decrypt
  # secrets/common.yaml and secrets/homelab.yaml, nothing else.
  sops.age.keyFile = lib.mkForce "/var/lib/sops-nix/key.txt";
}
