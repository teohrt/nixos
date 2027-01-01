# Troubleshooting

Symptom first. For sops errors, see [Secrets](secrets.md#troubleshooting).

## alpha

- **A setup unit failed** (`portainer-settings`, `xyops-sync`, ...): check
  `journalctl -u <unit>`. On a first install they can time out while images
  download; `systemctl restart` them.
- **Sonarr/Radarr/Prowlarr return 400**: the Host isn't in the app's
  `ALLOWEDHOSTS` (`alpha` and the container name). Browse via `alpha:<port>`,
  or add the name in `arr.nix`.
- **Sonarr/Radarr/Prowlarr show their own Forms login**: the request isn't
  coming from a local address, or nginx sent `X-Forwarded-For`
  ([Trust and logins](homelab.md#trust-and-logins)).
- **New node joined Tailscale as `<name>-1`**: see the
  [after-reimage checklist](adding-a-homelab-node.md#after-a-reimage).

## beta

- **`/mnt/beta_data` or a folder in it is missing or empty**: on beta, check
  `zpool status` and `findmnt -t zfs`; folders that aren't mounted aren't
  shared. After beta boots or joins the tailnet, allow a few minutes.
- **Programs using the array hang**: it's probably `SUSPENDED`; see
  [A drive or the enclosure disconnected](beta.md#a-drive-or-the-enclosure-disconnected).
- **`exportfs: Failed to resolve <name>`** in the log: that machine isn't on
  the tailnet. Harmless; the other machines keep their access.
- **The VM hangs on reboot**: the `qxl` video driver can lock up. Use `virtio`
  video.

## Downloads never reach the library

Radarr's root folder is wrong (e.g. `/data/torrents/movies` instead of
`/data/media/movies`), so nothing is hardlinked. Fix it in the UI, or move
existing movies over the API. Radarr publishes only on loopback, at its port plus
10000, so these talk to `127.0.0.1:17878` on alpha:

```bash
# Get the Radarr API key from its config
RADARR_KEY=$(ssh root@alpha "grep -oP '(?<=<ApiKey>).*(?=</ApiKey>)' /srv/radarr/config.xml")

# Add the correct root folder
ssh root@alpha "curl -s -X POST \
  -H 'X-Api-Key: $RADARR_KEY' \
  -H 'Content-Type: application/json' \
  -d '{\"path\": \"/data/media/movies\"}' \
  http://127.0.0.1:17878/api/v3/rootfolder"

# Move all movies from the old root folder to the new one
ssh root@alpha "curl -s -H 'X-Api-Key: $RADARR_KEY' http://127.0.0.1:17878/api/v3/movie | \
  jq -c '.[] | select(.rootFolderPath == \"/data/torrents/movies\") | .id' | \
  while read id; do
    movie=\$(curl -s -H \"X-Api-Key: $RADARR_KEY\" http://127.0.0.1:17878/api/v3/movie/\$id)
    updated=\$(echo \"\$movie\" | jq '.path = (.path | gsub(\"/data/torrents/movies\"; \"/data/media/movies\")) | .rootFolderPath = \"/data/media/movies\"')
    curl -s -o /dev/null -w \"Movie \$id: HTTP %{http_code}\n\" -X PUT \
      -H \"X-Api-Key: $RADARR_KEY\" \
      -H 'Content-Type: application/json' \
      -d \"\$updated\" http://127.0.0.1:17878/api/v3/movie/\$id
  done"

# Delete the old root folder (get its ID first)
ssh root@alpha "curl -s -H 'X-Api-Key: $RADARR_KEY' http://127.0.0.1:17878/api/v3/rootfolder | \
  jq '.[] | select(.path == \"/data/torrents/movies\") | .id'"
# Then: curl -X DELETE -H 'X-Api-Key: ...' http://127.0.0.1:17878/api/v3/rootfolder/<id>
```
