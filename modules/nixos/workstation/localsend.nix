# LocalSend: the app, plus its firewall port for LAN device discovery and file transfer.
{ pkgs, ... }:
{
  environment.systemPackages = [ pkgs.localsend ];

  networking.firewall = {
    allowedTCPPorts = [ 53317 ];
    allowedUDPPorts = [ 53317 ];
  };
}
