# Docker container runtime with socket activation (starts on first use, not at boot)
{ config, lib, ... }:
{
  # The host's address on the docker0 bridge. Containers reach the host here,
  # and apps publish ports here that only containers and the host may use.
  # Set explicitly so modules can rely on it instead of Docker's default.
  options.homelab.dockerBridge = lib.mkOption {
    type = lib.types.str;
    default = "172.17.0.1";
    description = "Host address on the docker0 bridge.";
  };

  config.virtualisation.docker = {
    enable = true;
    enableOnBoot = false; # start daemon on-demand via socket activation instead of at boot
    daemon.settings.bip = "${config.homelab.dockerBridge}/16";
  };
}
