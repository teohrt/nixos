_: {
  virtualisation.oci-containers.backend = "docker";
  virtualisation.oci-containers.containers.tdarr = {
    image = "ghcr.io/haveagitgat/tdarr:latest";
    ports = [
      "8265:8265"
      "8266:8266"
    ];
    volumes = [
      "/srv/tdarr/server:/app/server"
      "/srv/tdarr/configs:/app/configs"
      "/srv/tdarr/logs:/app/logs"
      "/srv/data/media:/media"
      "/srv/tdarr/temp:/temp"
    ];
    environment = {
      PUID = "1000";
      PGID = "1000";
      TZ = "Etc/UTC";
      serverIP = "0.0.0.0";
      serverPort = "8266";
      webUIPort = "8265";
      internalNode = "true";
      nodeName = "alpha";
    };
  };

  systemd.tmpfiles.rules = [
    "d /srv/tdarr 0755 root root -"
    "d /srv/tdarr/server 0755 1000 1000 -"
    "d /srv/tdarr/configs 0755 1000 1000 -"
    "d /srv/tdarr/logs 0755 1000 1000 -"
    "d /srv/tdarr/temp 0755 1000 1000 -"
  ];

  networking.firewall.allowedTCPPorts = [
    8265
    8266
  ];
}
