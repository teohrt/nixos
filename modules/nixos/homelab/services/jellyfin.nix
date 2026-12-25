{ config, ... }:
{
  virtualisation.oci-containers.backend = "docker";
  virtualisation.oci-containers.containers.jellyfin = {
    image = "jellyfin/jellyfin:12.4@sha256:fea863d0cd9ec445985d9c75fc6ed64e38a1d2766cf0c250a33d553f4fc1b771";
    # Docker bridge only, for Seerr (arr.nix) at alpha:8096. Clients use
    # http://alpha:8096 over the tailnet, served by nginx (authentik.nix).
    ports = [ "${config.homelab.dockerBridge}:${toString (config.homelab.backendPort 8096)}:8096" ];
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
}
