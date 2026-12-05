_: {
  virtualisation.oci-containers.backend = "docker";
  virtualisation.oci-containers.containers.portainer = {
    image = "portainer/portainer-ce:latest";
    ports = [ "9443:9443" ];
    volumes = [
      "/var/run/docker.sock:/var/run/docker.sock"
      "/srv/portainer:/data"
    ];

  };

  systemd.tmpfiles.rules = [
    "d /srv/portainer 0755 root root -"
  ];

  networking.firewall.allowedTCPPorts = [ 9443 ];
}
