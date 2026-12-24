# Follow-ups: 23 Dec 2026 review (branch `fix/clean-up-homelab-impl`)

Phases 0–4 of `2026-12-23-overall-review.md` are implemented and evaluated
(all hosts dry-build, `nix flake check` passes). Phase 5 (node #2) is deferred
until a second node is planned. What's left needs alpha or the owner.

Delete this file once every box is ticked.

## 1. Deploy alpha (first deploy with the new secrets and ingress)

alpha currently holds a workstation age key at
`/home/trace/.config/sops/age/keys.txt`. After this deploy it reads the homelab
key from `/var/lib/sops-nix/key.txt` instead, so install that key first or
sops-nix can't decrypt anything.

```bash
# from a workstation, repo root, in `nix develop`
ssh root@alpha 'install -d -m700 /var/lib/sops-nix'
scp ~/.config/sops/age/homelab.txt root@alpha:/var/lib/sops-nix/key.txt
ssh root@alpha 'chmod 600 /var/lib/sops-nix/key.txt /etc/initial-password-hash'
deploy .#alpha                      # deploy-rs rolls back if alpha stops responding
```

- [x] Key installed, `initial-password-hash` is 600
- [x] `deploy .#alpha` succeeded
- [x] `ssh root@alpha 'systemctl --failed; ls /run/secrets'`: nothing failed;
      no `*github*` or `tailscale_ssh_private_key`

qBittorrent restarts once (same image, same `/srv/qbittorrent` and
`/srv/data`), resuming from its fastresume data.

## 2. In-app settings (things break until these are done)

The full list with exact values is in `docs/adding-a-homelab-node.md` (the
in-app setup waves). In short:

- [x] Sonarr, Radarr and Prowlarr open straight after the Authentik login
      (their own login is skipped for nginx and the arr network).
- [x] Sonarr/Radarr/Prowlarr → Download Clients → qBittorrent: host
      `qbittorrent`, port 8080 (no username or password: qBittorrent trusts
      the arr network).
- [x] Prowlarr → Apps: Prowlarr `http://prowlarr:9696`, Sonarr
      `http://sonarr:8989`, Radarr `http://radarr:7878`, then Sync App Indexers.
- [x] Prowlarr → FlareSolverr proxy: `http://flaresolverr:8191/`.
- [x] Seerr → Services: Radarr host `radarr`, Sonarr host `sonarr` (Jellyfin
      stays `alpha:8096`).

## 3. Verify the exposure fixes

Run on alpha. Each probe should now fail (403, refused, or timeout); they
returned 200 before. The arr network is one trust zone, so its containers
reaching each other without a login is expected and not probed.

```bash
docker exec jellyfin curl -s -m5 -H 'X-Authentik-Username: akadmin' http://172.17.0.1:8082/api/users    # refused
docker exec jellyfin curl -s -m5 -H 'X-Authentik-Username: akadmin' http://172.17.0.1:5522/             # refused
docker exec jellyfin curl -s -m5 http://172.17.0.1:8989/initialize.json                                 # refused
docker exec homepage wget -qO- --post-data='' http://homepage-docker-proxy:2375/containers/homepage/stop # 403
ss -tlnp   # no 0.0.0.0/[::] listeners except :22
```

Still working:

- [x] `curl -s http://127.0.0.1:8080/api/v2/app/version` on alpha returns a version
- [x] Homepage loads at `http://alpha:3000` with container stats and the Gluetun widget
- [ ] `systemctl status xyops-sync portainer-settings` succeeded; Portainer OAuth login works
- [x] Sonarr/Radarr download-client tests, Prowlarr sync and FlareSolverr test, Seerr service tests pass
- [ ] Jellyfin playback, Immich upload, RomM upload through nginx
- [x] Gluetun without the tailnet carve-out: `docker exec gluetun iptables -S OUTPUT` has no
      `192.168.1.0/24` or `100.64.0.0/10` rules, and the qBittorrent WebUI loads
- [x] Gluetun logs showed a possible OpenVPN reconnect loop before this change; check it is connected
- [ ] On each workstation, `systemctl status mount-alpha-data` works with the pinned host key
      (if it fails, a stale entry in `/root/.ssh/known_hosts` is the likely cause)

If something misbehaves in an arr-network container, `--cap-drop=NET_RAW` is
the first suspect.

## 4. Clean up alpha

Only after the services are healthy:

```bash
ssh root@alpha 'rm /home/trace/.config/sops/age/keys.txt; rmdir -p /home/trace/.config/sops/age 2>/dev/null; rm -f /home/trace/.ssh/tailscale_ed25519'
```

- [ ] Workstation age key removed from alpha
- [ ] Dangling `tailscale_ed25519` link removed

## 5. Rotate exposed credentials

alpha held the workstation age key and the tailnet SSH key in plaintext, and a
few values were printed into a Claude session during the work.

- [ ] Tailnet SSH key (`tailscale_ssh_private_key`, authorized everywhere):
      new keypair → `sops secrets/workstation.yaml` → replace the public key in
      `modules/nixos/core/default.nix` → rebuild workstations, deploy alpha
- [ ] Zach NAS SMB password (`zach_nas_smb_credentials`, `secrets/common.yaml`)
- [ ] `romm_db_root_password` and `romm_auth_secret_key` (`secrets/homelab.yaml`;
      the DB password must also be changed inside MariaDB)
- [ ] qBittorrent `WebUI\APIKey` (regenerate in qBittorrent)
- [ ] Optional: the workstation age keys and the GitHub SSH keys, which alpha
      could decrypt until step 4

## 6. Store the homelab key

- [ ] `~/.config/sops/age/homelab.txt` (generated on framework-16) saved in
      1Password, and copied to my-thinkpad if `reimage` should work from there

## Open, not scheduled

From the docs rewrite; documented in `docs/homelab.md`, not fixed:

- No backups of `/srv`: a reimage loses all app state.
- No remote LUKS unlock: every bare-metal reboot needs a console.
- Homepage's socket proxy allows container inspect, which exposes env-file
  secrets (Authentik, Immich, RomM).
- alpha's `hardware.nix` and disko device still describe the VM (`/dev/vda` in
  `hosts/homelab/alpha/default.nix`,
  qemu-guest, `enp1s0` in Homepage); the bare-metal `reimage` regenerates
  `hardware.nix`, but the disko device and the interface name need editing.
- Service modules hardcode `alpha`/`ingressIP` (Phase 5).
