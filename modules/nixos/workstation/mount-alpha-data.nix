{ pkgs, username, ... }:
{
  # alpha's SSH host key, so the mount verifies it is talking to alpha.
  # `reimage` restores it from alpha_ssh_host_ed25519_key in
  # secrets/homelab.yaml, so it survives reinstalls; it only changes if that
  # secret does.
  programs.ssh.knownHosts.alpha.publicKey =
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHTQGZ4PhTWct6ybaXcG+1WRzu39P+g6PFB4qGYnIHJ7";

  # Mounted on first access (systemd automount), not at boot or on switch, so
  # alpha being offline never fails a unit until something touches the path.
  # When alpha is unreachable, access errors after ~10s instead of hanging.
  fileSystems."/mnt/alpha_data" = {
    device = "root@alpha:/srv/data";
    fsType = "sshfs";
    noCheck = true;
    options = [
      "noauto"
      "x-systemd.automount"
      "x-systemd.mount-timeout=10s"
      "_netdev"
      "allow_other"
      "uid=1000"
      "gid=100"
      "reconnect"
      "ServerAliveInterval=30"
      "ServerAliveCountMax=3"
      "ConnectTimeout=5"
      "StrictHostKeyChecking=yes"
      "IdentityFile=/home/${username}/.ssh/tailscale_ed25519"
      "ssh_command=${pkgs.openssh}/bin/ssh"
    ];
  };
}
