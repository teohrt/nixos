{ pkgs, username, ... }:
{
  systemd.services.mount-alpha-media = {
    description = "Mount alpha's media directory via SSHFS";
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
      ExecStartPre = "${pkgs.coreutils}/bin/mkdir -p /mnt/alpha_media";
      ExecStart = pkgs.writeShellScript "mount-alpha-media" ''
        sshfs root@alpha:/srv/media /mnt/alpha_media \
          -o IdentityFile=/home/${username}/.ssh/tailscale_ed25519 \
          -o StrictHostKeyChecking=no \
          -o ConnectTimeout=5 \
          -o allow_other \
          -o reconnect \
          -o ServerAliveInterval=30 \
          -o ServerAliveCountMax=3 \
          -o uid=1000,gid=100
      '';
      ExecStop = "${pkgs.fuse3}/bin/fusermount3 -u /mnt/alpha_media";
      TimeoutStopSec = 5;
    };

    unitConfig.StartLimitIntervalSec = 30;
    unitConfig.StartLimitBurst = 15;
  };
}
