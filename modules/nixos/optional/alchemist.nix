_: {
  virtualisation.oci-containers.backend = "docker";
  virtualisation.oci-containers.containers.alchemist = {
    image = "ghcr.io/bybrooklyn/alchemist:latest";
    ports = [ "3001:3000" ];
    volumes = [
      "/srv/alchemist/config:/app/config"
      "/srv/alchemist/data:/app/data"
      "/srv/data/media:/media"
      "/srv/alchemist/temp:/tmp"
    ];
    environment = {
      ALCHEMIST_CONFIG_PATH = "/app/config/config.toml";
      ALCHEMIST_DB_PATH = "/app/data/alchemist.db";
      PUID = "1000";
      PGID = "1000";
    };
  };

  systemd.tmpfiles.rules = [
    "d /srv/alchemist 0755 root root -"
    "d /srv/alchemist/config 0755 1000 1000 -"
    "d /srv/alchemist/data 0755 1000 1000 -"
    "d /srv/alchemist/temp 0755 1000 1000 -"
  ];

  networking.firewall.allowedTCPPorts = [ 3001 ];
}
