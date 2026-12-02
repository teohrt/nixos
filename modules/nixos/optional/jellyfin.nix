{ pkgs, ... }:
{
  virtualisation.oci-containers.backend = "docker";
  virtualisation.oci-containers.containers.jellyfin = {
    image = "jellyfin/jellyfin:latest";
    ports = [ "8096:8096" ];
    volumes = [
      "/srv/jellyfin/config:/config"
      "/srv/jellyfin/cache:/cache"
      "/srv/data/media/movies:/media/movies:ro"
      "/srv/data/media/tv:/media/tv:ro"
    ];
  };

  systemd.tmpfiles.rules = [
    "d /srv/jellyfin 0755 root root -"
    "d /srv/jellyfin/config 0755 root root -"
    "d /srv/jellyfin/cache 0755 root root -"
  ];

  networking.firewall.allowedTCPPorts = [ 8096 ];
}
