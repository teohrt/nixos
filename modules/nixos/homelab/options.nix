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

  # Browsers use http://alpha:<port>, served by nginx on 0.0.0.0:<port>
  # (authentik.nix). The app behind it publishes on backendPort <port>
  # instead, so the two never hold the same port.
  options.homelab.backendPort = lib.mkOption {
    type = lib.types.functionTo lib.types.port;
    default = port: port + 10000;
    readOnly = true;
    description = "Host port an app publishes on, given its browser-facing port.";
  };

  config.virtualisation.docker.daemon.settings.bip = "${config.homelab.dockerBridge}/16";
}
