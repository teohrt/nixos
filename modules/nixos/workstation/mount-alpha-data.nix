{ pkgs, username, ... }:
{
  # alpha's SSH host key, so the mount verifies it is talking to alpha.
  # `reimage` restores it from alpha_ssh_host_ed25519_key in
  # secrets/homelab.yaml, so it survives reinstalls; it only changes if that
  # secret does.
  programs.ssh.knownHosts.alpha.publicKey =
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHTQGZ4PhTWct6ybaXcG+1WRzu39P+g6PFB4qGYnIHJ7";

  systemd.services.mount-alpha-data = {
    description = "Mount alpha's data directory via SSHFS";
    after = [ "tailscaled-autoconnect.service" ];
    wants = [ "tailscaled-autoconnect.service" ];
    wantedBy = [ "multi-user.target" ];

    path = [
      pkgs.sshfs
      pkgs.fuse3
      pkgs.util-linux
      pkgs.openssh
    ];

    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      Restart = "on-failure";
      RestartSec = 2;
      ExecStartPre = "${pkgs.coreutils}/bin/mkdir -p /mnt/alpha_data";
      ExecStart = pkgs.writeShellScript "mount-alpha-data" ''
        sshfs root@alpha:/srv/data /mnt/alpha_data \
          -o IdentityFile=/home/${username}/.ssh/tailscale_ed25519 \
          -o StrictHostKeyChecking=yes \
          -o ConnectTimeout=5 \
          -o allow_other \
          -o reconnect \
          -o ServerAliveInterval=30 \
          -o ServerAliveCountMax=3 \
          -o uid=1000,gid=100
      '';
      ExecStop = "${pkgs.fuse3}/bin/fusermount3 -u /mnt/alpha_data";
      TimeoutStopSec = 5;
    };

    unitConfig.StartLimitIntervalSec = 30;
    unitConfig.StartLimitBurst = 15;
  };
}
