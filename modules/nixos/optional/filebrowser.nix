_: {
  virtualisation.oci-containers.backend = "docker";
  virtualisation.oci-containers.containers.filebrowser = {
    image = "filebrowser/filebrowser:latest";
    ports = [ "8082:80" ];
    volumes = [
      "/srv:/srv"
      "/srv/filebrowser/database.db:/database.db"
    ];
    environment = {
      FB_DATABASE = "/database.db";
      FB_ROOT = "/srv";
      FB_PORT = "80";
    };
  };

  systemd.tmpfiles.rules = [
    "d /srv/filebrowser 0777 root root -"
    "f /srv/filebrowser/database.db 0666 root root -"
  ];

  networking.firewall.allowedTCPPorts = [ 8082 ];
}
