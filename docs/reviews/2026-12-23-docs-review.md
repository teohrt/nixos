# Docs Review: 23 Dec 2026 (branch `homelab`)

Scope: README.md, REVIEW.md, docs/*.md, docs/superpowers/**, doc-style headers in .nix files. Every claim below was checked against the code. Line numbers are from the files as of commit 2dc5b02.

## Verdict

`docs/homelab.md` is mostly accurate and well written as a tour. Everything else has drifted. `adding-a-host.md` has a module reference that is about 40% wrong. `adding-a-homelab-node.md` describes a desktop (LXQt) that doesn't exist, and a hardware-config step that can't work. The README misdescribes the host builders. Three security claims in the docs contradict each other or the code: the trusted-header logins, the Gluetun carve-out, and the firewall. They need to be checked on alpha before anyone relies on them. The docs also never mention the dev tooling (devShell, `reimage`, pre-commit, deploy checks).

---

## Critical

### C1. "Other containers can't pretend to be nginx" is contradicted by the repo's own explanation of the docker proxy
- **Claim:** `docs/homelab.md:271-273`: xyOps "only accepts those headers from `172.17.0.1` … so other containers can't pretend to be nginx." `modules/nixos/optional/xyops.nix:270-273,356` says the same ("nothing that runs elsewhere can do the same"). `modules/nixos/optional/filebrowser.nix:13` says "Only reachable through the proxy, since it binds the docker bridge."
- **Code and other docs:** `modules/nixos/optional/arr.nix:19-21` says "every request reaching them (other containers, host nginx …) comes from this address, because docker's port proxy rewrites the source." `docs/homelab.md:513-516` repeats it for qBittorrent: "Every request reaching it comes from that address." `xyops-sync` itself proves that any host process can get xyOps admin with plain `curl` and four headers (`xyops.nix:383-388`). If the source rewrite is real, then any container can send `X-Authentik-Groups: authentik Admins` to `172.17.0.1:5522` and become an xyOps admin. That includes qBittorrent, which is exposed to torrent peers. Any unprivileged host user can do the same. An xyOps admin can create plugins that run arbitrary commands with `/srv/data` and `/mnt` mounted read-write. The same request with `X-Authentik-Username: x` plus `X-Filebrowser-Role: admin` to `172.17.0.1:8082` gives File Browser admin over all of `/srv`, which includes `/srv/portainer` and `/srv/authentik/postgres` (`filebrowser.nix:6,29`; header set at `authentik.nix:48-50`).
- **Fix:** Test it on alpha first: `docker run --rm curlimages/curl -s -o /dev/null -w '%{http_code}\n' -H 'X-Authentik-Username: probe' -H 'X-Authentik-Groups: authentik Admins' http://172.17.0.1:5522/`, then the same against `:8082`. If the request gets in, rewrite the security sections in homelab.md (Login, Logins: Authentik only, the tradeoff paragraph at :518) to state plainly that the trusted principal is "anything on alpha, including every container." Remove "other containers can't pretend" from homelab.md, xyops.nix and filebrowser.nix. Separately, fix the design (a shared secret header from nginx, or a dedicated docker network for nginx-to-app traffic). Until then the docs must not claim the boundary exists.

## High

### H1. LXQt desktop with auto-login doesn't exist
- **Claim:** `docs/adding-a-homelab-node.md:3`: "The node runs LXQt as a lightweight desktop with auto-login." `docs/adding-a-host.md:79`: "(LXQt, services, etc.)".
- **Code:** No LXQt or auto-login anywhere (`grep -ri lxqt` only matches these two doc lines). `mkHomelabHost` (`flake.nix:152-165`) adds only disko and the password-hash file.
- **Fix:** Delete both mentions. Say the node is headless and the KVM is only for the LUKS prompt and recovery.

### H2. The hardware-config step fails as written
- **Claim:** `docs/adding-a-homelab-node.md:32-38,118-123`: "`hardware.nix` can be a placeholder — nixos-anywhere will generate the real one … `cat /etc/nixos/hardware-configuration.nix`."
- **Code:** nixos-anywhere generates nothing unless you pass `--generate-hardware-config`. Neither `reimage` (`flake.nix:246-250`) nor the manual command (`adding-a-homelab-node.md:97-101`) passes it. A flake install doesn't write `/etc/nixos/hardware-configuration.nix`, so the `cat` returns "No such file". A placeholder without the right initrd modules (`virtio_blk`, `nvme`, …) can also fail to boot.
- **Fix:** Add `--generate-hardware-config nixos-generate-config ./hosts/homelab/$HOST/hardware.nix` to `reimage` and to the docs, and drop the "placeholder" and `cat` steps. Otherwise, document running `nixos-generate-config --show-hardware-config` from the ISO shell before provisioning.

### H3. A new homelab node can't be reached by `ssh <host>`, `deploy` or `ssh trace@<host>`
- **Claim:** `docs/adding-a-homelab-node.md:121,132,146` and `docs/adding-a-host.md:111` (`deploy .#<hostname>`).
- **Code:** The only key authorized on hosts is `trace@tailnet` (`modules/nixos/core/default.nix:89`). Its private half `~/.ssh/tailscale_ed25519` is used only for the host aliases hardcoded in `modules/home/optional/ssh.nix:21-35` (`thinkpad`, `framework`, `alpha`). For any other host, ssh and deploy-rs won't offer that key unless it happens to be in the agent already.
- **Fix:** Add a step: "add a `<hostname>` entry to `modules/home/optional/ssh.nix` (IdentityFile `~/.ssh/tailscale_ed25519`) and rebuild the workstation." Better still, use a `Host *` match on the tailnet domain.

### H4. The deploy node entry is a buried prerequisite
- **Claim:** `docs/adding-a-host.md:85-98` (register the host) then `:111` (`deploy .#<hostname>`). `docs/adding-a-homelab-node.md` only shows the `deploy.nodes.<hostname>` block under "Day-to-Day Management" (`:159-170`), after provisioning.
- **Code:** `deploy` fails without `deploy.nodes.<host>` (`flake.nix:183-190`). `checks` only cover nodes listed there (`flake.nix:194`).
- **Fix:** Move the `deploy.nodes` block into step 1 of adding-a-homelab-node and into step 6 of adding-a-host. Better, generate `deploy.nodes` from a list in flake.nix so the docs need one line.

### H5. Reimaging silently breaks Authentik ingress and the MagicDNS name, despite "nixos-anywhere handles everything"
- **Claim:** `docs/adding-a-homelab-node.md:114` ("No bootstrap config, no second rebuild needed"), `:254-256` ("nixos-anywhere handles everything"), `docs/homelab.md:621-629`.
- **Code:** `ingressIP = "100.105.249.43"` is hardcoded (`modules/nixos/optional/authentik.nix:18`). A reimage creates a new Tailscale node key, which normally means a new IP, and the old `alpha` record may still hold the name (the new node becomes `alpha-1`). `ip_nonlocal_bind` (`authentik.nix:308`) hides the failure: nginx binds a dead address and starts without error. The SSH host key also changes, so `deploy` and `mount-alpha-data` hit a known_hosts mismatch. `mount-alpha-data` hides that too with `StrictHostKeyChecking=no` (`modules/nixos/optional/mount-alpha-data.nix:25`).
- **Fix:** Add a "After a reimage" checklist: delete the old node in the Tailscale admin, then check `tailscale ip -4` against `ingressIP` and redeploy if they differ. Run `ssh-keygen -R alpha` on workstations. Longer term, derive the bind address at runtime or pin the Tailscale IP.

### H6. The homelab age key is the workstation's private key, and the docs present that as a feature
- **Claim:** `docs/secrets.md:10,122`, `docs/adding-a-host.md:19`, `docs/homelab.md:573-575,624-629`: "the workstation's age key is copied automatically … no manual restore needed."
- **Code:** `reimage` copies `~/.config/sops/age/keys.txt` from whichever workstation runs it (`flake.nix:243`). `.sops.yaml` lists only `my-thinkpad` and `framework-16` and no node key. Every secret is declared in core `sops.nix`, so every host decrypts every secret, including the workstation SSH keys and `tailscale_ssh_private_key`, which is the key authorized on all hosts (`modules/nixos/core/sops.nix:9-45`, `core/default.nix:89`). Compromising alpha, a box running torrent and internet-facing containers, therefore gives workstation-equivalent access to all secrets and SSH as `trace` to every host. Alpha also can't be revoked without rotating a workstation key.
- **Fix:** At minimum, document the blast radius in secrets.md and homelab.md. Recommended: give each homelab node its own age key (for example ssh-to-age of the host key), add it to `.sops.yaml`, and split secrets per host or role (`secrets/homelab.yaml`). Move homelab-only secret declarations out of `core/sops.nix` into the modules that use them.

### H7. The firewall isn't what limits Docker-published ports
- **Claim:** `docs/homelab.md:105` ("open the ports they need in `networking.firewall.allowedTCPPorts`") and `:586-591` (the ports in `allowedTCPPorts` "are open on every interface").
- **Code:** Ports published as `"PORT:PORT"` (`jellyfin.nix:6`, `immich.nix:38`, `romm.nix:65`, `homepage.nix:174`, `arr.nix:107,160,175`) are DNAT'd by Docker and pass through FORWARD, not the NixOS INPUT chain. Removing them from `allowedTCPPorts` won't close them. The docs make the firewall look like the control.
- **Fix:** State that a host-port publish is reachable on every interface whatever the NixOS firewall says. To restrict a port, bind it in `ports` (`127.0.0.1:` or the bridge, as the Authentik-gated apps already do). Then either drop the redundant `allowedTCPPorts` entries or comment them as documentation only.

### H8. The Gluetun kill-switch carve-out rationale is stale and overstated
- **Claim:** `docs/homelab.md:333-339,606-609`: `FIREWALL_OUTBOUND_SUBNETS=192.168.1.0/24,100.64.0.0/10` exists "so `alpha:8080` still works over Tailscale and the LAN", and is "scoped as narrowly as possible."
- **Code:** `:8080` is now published only on the docker bridge (`arr.nix:106`). Browsers reach it via nginx, and per the docs' own claim every request arrives from `172.17.0.1`. Tailnet and LAN clients therefore never talk to Gluetun directly, so the carve-out likely does nothing for its stated purpose. What it still does is let qBittorrent send non-VPN traffic to the entire tailnet and to `192.168.1.0/24`. That subnet isn't even alpha's network: homelab.md:589 says alpha is on `192.168.122.0/24`.
- **Fix:** Verify that the WebUI still works through nginx with `FIREWALL_OUTBOUND_SUBNETS` removed. If it does, remove it and update both homelab.md passages. If something still needs it, document what and why.

### H9. FlareSolverr is an unauthenticated SSRF path into the bridge-only apps
- **Claim:** `docs/homelab.md:49` lists FlareSolverr under "Open" with no caveat, and `:499-500` says "Nothing reaches the apps from outside without signing in to Authentik."
- **Code:** FlareSolverr is published on all interfaces (`arr.nix:175,211`) and runs on the default bridge. Anyone on alpha's LAN can ask it to GET `http://172.17.0.1:8080/api/v2/...`, which is qBittorrent with its auth whitelisted for that source (`arr.nix:94-95`), and the request skips Authentik.
- **Fix:** Bind FlareSolverr to the bridge (`${dockerBridge}:8191:8191`). Prowlarr is its only client. Then correct the "Open" list and the "Nothing reaches the apps" sentence. Apply the same reasoning to Gluetun `:8000`, which needs no client outside alpha except Homepage.

## Medium

### M1. Module reference tables in adding-a-host.md are wrong
- `docs/adding-a-host.md:124,126` lists `docker.nix` and `sops.nix` under `modules/nixos/optional/`. Both are core (`modules/nixos/core/default.nix:3-9`).
- `:134,136,137`: `desktop/waybar.nix`, `desktop/wallpaper.nix` and `desktop/hyprlock.nix` don't exist. They were replaced by `desktop/noctalia.nix`.
- Missing NixOS modules: `thunar`, `privacy`, `wine`, `kvm`, `localsend`, `vpn`, `mount-alpha-data`, `nautilus` (orphaned), `monitoring` (orphaned), and every homelab module (`arr`, `authentik`, `filebrowser`, `homepage`, `immich`, `jellyfin`, `portainer`, `romm`, `xyops`, `disko`). Missing home modules: `noctalia`, `browser-chooser`, `slack`, `claude-desktop`, `claude-mcp`.
- The tables imply per-host opt-in. In reality everything is bundled by `modules/{nixos,home}/optional/workstation.nix` and always included by `mkWorkstationHost` (`flake.nix:139,141`).
- **Fix:** Replace the hand-written tables with a short description of the bundles plus a pointer to `workstation.nix`, or generate them. Keep homelab modules in homelab.md.

### M2. The README misdescribes the builders and core
- `README.md:29`: "`mkHomelabHost` (adds SSH only)". SSH is in core for every host (`modules/nixos/core/tailscale.nix:34-43`). `mkHomelabHost` disables home-manager and adds disko and the initial password hash (`flake.nix:152-165`).
- `README.md:24`: core = "nix settings, bootloader, user, shell". It also imports docker, **smb (mounts Zach's NAS on every host, workstations included)**, sops, tailscale and base-tools (`core/default.nix:3-9`, `core/smb.nix`).
- `README.md:26`: "Opt-in system modules". The homelab modules also live there, so `optional/` mixes the workstation bundle with server workloads.
- `README.md:25-27` has no line for `modules/home/themes.nix` or `secrets/`.
- **Fix:** Rewrite the Structure section from `flake.nix:90-165` and add Dev and Deploy sections (see M6).

### M3. adding-a-homelab-node.md step 5 duplicates `reimage` and fails outside the devShell or zsh
- `docs/adding-a-homelab-node.md:89-104` is a hand copy of `reimage` (`flake.nix:231-251`). `read -s "VAR?prompt"` is zsh-only syntax and errors in bash. `mkpasswd` and `nixos-anywhere` aren't on PATH, because the devShell only provides them inside `reimage` via store paths. There's no `trap`, so a failure leaves the age key and hash in `$EXTRA`. The doc never mentions `reimage`; only homelab.md:621-626 does.
- **Fix:** Replace the block with `nix develop` then `reimage <host> <ip>`, and keep a short explanation of what it does.

### M4. The LUKS passphrase hash persists on disk, possibly world-readable
- **Claim:** `docs/homelab.md:627-629`: "the passphrase is typed interactively and discarded". `docs/adding-a-homelab-node.md:106`: "Nothing is stored".
- **Code:** A SHA-512 crypt of the passphrase, which is also the LUKS key, is written to `/etc/initial-password-hash` and stays there (`flake.nix:161-162,241`). It's created under the default umask, so probably `0644`. Cracking it offline yields the disk key and the root password.
- **Fix:** Run `stat /etc/initial-password-hash` on alpha. `chmod 600` it in `reimage`, or delete it after first boot. Reword the docs ("its hash is kept at …"). Consider using different LUKS and login secrets.

### M5. `--extra-files` ownership of the age key isn't covered
- `reimage` creates `/home/trace/.config/sops/age/keys.txt` through `--extra-files` (`flake.nix:242-248`), which copies files as root unless you pass `--chown`. sops-nix still works (it runs as root), but `trace` may be unable to run `sops` on the node, even though `SOPS_AGE_KEY_FILE` points there (`core/default.nix:102`).
- **Fix:** Verify ownership on alpha. If it's root-owned, add `--chown /home/trace 1000:100` to `reimage`, or document that `sops` editing happens on workstations only.

### M6. Dev tooling isn't documented anywhere
- Undocumented: `.envrc` (`use flake`) and direnv. The pre-commit hooks: nixfmt, statix and selene on commit, and `nix-build-check` on pre-push (`flake.nix:195-223`). The devShell also writes `.luarc.json` on every entry (`flake.nix:256-267`), and `deployChecks` is included.
- `nix-build-check` only builds `framework-16 my-thinkpad` (`flake.nix:209`). **alpha is never build-checked before push**, and new hosts have to be added by hand. No doc says this.
- **Fix:** Add a "Development" section to the README covering devShell contents, hooks, `nix flake check`, and that new hosts must be added to the `nix-build-check` loop. Better, make the loop derive hosts from `nixosConfigurations`.

### M7. homelab.md contradicts itself about exposure
- `docs/homelab.md:33-34` says "Every service is reached over Tailscale". `:586-591` says the open ports are also reachable from the LAN.
- `docs/homelab.md:586-588` lists the open ports and omits RomM `:8085` (`romm.nix:115`).
- **Fix:** Make the overview say "tailnet, plus alpha's local network for the Open group", and add RomM to the list.

### M8. Homepage's docker socket isn't "read-only"
- **Claim:** `docs/homelab.md:291-292`: "read-only access to `/var/run/docker.sock`".
- **Code:** `homepage.nix:176` uses `:ro`. On a socket that only blocks writing to the inode, not Docker API calls, so it's full root-equivalent access. Homepage is also published on all interfaces with `HOMEPAGE_ALLOWED_HOSTS = "*"` (`homepage.nix:174,186`).
- **Fix:** Reword the doc. Consider a docker-socket-proxy limited to read endpoints.

### M9. docs/superpowers/ is gitignored, stale, and every task is still unchecked
- `.gitignore:16` ignores `docs/superpowers/`, so these files exist only on this machine. Anyone reading the repo never sees them, but local agents do. All three plans show every task unchecked (22/22/36 `- [ ]`) even though the work has shipped.
- `plans/2026-12-01-vpn-arr-stack.md` and `specs/2026-12-01-vpn-arr-stack-design.md` say every arr app shares Gluetun's namespace and uses `/srv/media`. That's superseded: only qBittorrent does, and the path is `/srv/data/media` (`arr.nix:141`).
- `plans/2026-12-14-authentik-nginx-forward-auth.md` and `specs/2026-12-14-…-design.md` describe an nginx container, `nginx-proxy.nix`, Redis, and qBittorrent on 9443. That's superseded by the simplify plan, and those files no longer exist.
- `plans/2026-12-15-simplify-authentik.md` matches the current code but is a finished work log.
- `plans/arr-proposal.html` is an untracked HTML proposal.
- **Fix:** Delete them. Or, if the design rationale is worth keeping, move one condensed "decisions" note into `docs/` (tracked) and delete the rest. Don't keep superseded plans where agents will read them as current.

### M10. `smb.nix` and `mount-alpha-data.nix` are undocumented cross-host couplings
- Every host, workstations included, mounts Zach's NAS at `/mnt/zach_nas` (`core/smb.nix`). homelab.md:188 mentions it only in passing.
- Every workstation SSHFS-mounts `root@alpha:/srv/data` at `/mnt/alpha_data` with `StrictHostKeyChecking=no` (`optional/mount-alpha-data.nix:23-25`). This is the only consumer of alpha's root SSH besides deploy, and it isn't documented.
- **Fix:** Document both in homelab.md under a "Storage and mounts" section. Move `smb.nix` out of core into a role module. Pin alpha's host key instead of `StrictHostKeyChecking=no`.

### M11. Orphaned modules with security-relevant contents
- `modules/nixos/optional/monitoring.nix` isn't imported anywhere. It hardcodes `security.secret_key = "SW2YcwTIb9zpOOhoPsMm"` (`:178`) and anonymous Grafana `Admin` (`:179-182`). Its Prometheus port 9090 (`:12`) would collide with Authentik's `uiPort` 9090 (`authentik.nix:10`) if it were ever imported on alpha. Its header (`:1-2`) reads as if it were active. `nautilus.nix` is also orphaned.
- **Fix:** Delete both, or import and document them. If kept, move the Grafana key to sops.

## Low

- **L1.** `docs/adding-a-host.md:35`: `nix build nixos-hardware --print-path` isn't a valid flag (nix has `--print-out-paths`), and nixos-hardware has no default package. Use `nix flake show github:NixOS/nixos-hardware` or browse the repo.
- **L2.** `docs/adding-a-host.md:153-154` lists "Zoom XWayland scaling overlay" and "Monitor scaling overrides". Neither is in `hosts/workstations/framework-16/default.nix` (only WirePlumber, Bluetooth auto-switch and the speaker-profile fallback remain).
- **L3.** `docs/secrets.md:15-22,36-53` tells you to generate an admin key and add `&admin` to `.sops.yaml`. The real `.sops.yaml` has no admin key, so either the guide is aspirational or recovery depends on a workstation key backup. Pick one and document it.
- **L4.** `docs/secrets.md:124-140` ("add entries in `modules/nixos/core/sops.nix`") pushes every new secret to every host. Say where homelab-only secrets should go once the restructure lands. It also doesn't mention `sops.templates` (used in `authentik.nix:241`, `immich.nix:6`, `romm.nix:29`), which is how most homelab secrets are actually consumed.
- **L5.** `docs/homelab.md:565-568`'s secrets list omits `romm_*`, `zach_nas_smb_*`, `tailscale_ssh_private_key` and `work_github_ssh_private_key` (`core/sops.nix`). Replace the list with "see `core/sops.nix`".
- **L6.** `docs/homelab.md:228` says declared xyOps jobs live in `hosts/homelab/alpha/default.nix`, but none are declared there today. The `title` and `enable` options (`xyops.nix:159-202`) aren't documented. Say "would go in", and list all options or point to `xyops.nix:303`.
- **L7.** `docs/adding-a-homelab-node.md:20` and `docs/homelab.md:27` say `mkHomelabHost` provides "core, docker, sops, tailscale, disko". It also pulls in smb (the NAS mount) and base-tools, which install desktop apps on a headless server (`vlc`, `qbittorrent`, `localsend` in `core/base-tools.nix`). Document it, or move those packages out of core.
- **L8.** `REVIEW.md` is a point-in-time artifact at the repo root, with stale items and paths:
  - `:38` "Zoom overlay" is still open, but the code is gone.
  - `:46` says claude-desktop doesn't follow nixpkgs, but it does now (`flake.nix:36`). sops-nix still doesn't.
  - `:38,41` use `hosts/framework-16/...`, which is now `hosts/workstations/framework-16/...`.
  - `:58` gives `desktop.nix:159` for the hyprlock PAM entry, which is now `:194`.
  - `:67` cites `.luarc.json:2` "Lua 5.1", but `.luarc.json` is generated as 5.4 (`flake.nix:258`) and `selene.toml` uses `std = "hyprland"`.
  - **Fix:** Move it to `docs/reviews/2026-08-19-code-review.md`, and re-verify or close the items.
- **L9.** `mkHomelabHost` hardcodes `users.users.trace` (`flake.nix:162`) instead of `${username}`, while every doc example uses `username`.

## Nit

- **N1.** `docs/homelab.md:572`: "nothing decrypted ever touches disk". The age key, Portainer's DB (which holds the OAuth secret) and Authentik's Postgres are all on disk, inside LUKS. Say "secrets files are on tmpfs".
- **N2.** `docs/adding-a-homelab-node.md:189`: Portainer at `http://alpha:9443`. Port 9443 is normally Portainer's HTTPS port; here it's plain HTTP via nginx to bridge `:9000` (`authentik.nix:70-72`, `portainer.nix:88`). Worth one clause to avoid "why no TLS" confusion.
- **N3.** `docs/adding-a-host.md:51` homelab template takes `pkgs` but doesn't use it, and repeats the root-SSH block that every homelab host needs. Move it into `mkHomelabHost` and drop it from the docs.
- **N4.** `docs/homelab.md` repeats the post-deploy UI steps already in `adding-a-homelab-node.md` §8 (`homelab.md:394-436` vs `adding-a-homelab-node.md:174-252`). Keep one copy (the node guide) and link to it.
- **N5.** `README.md:4`'s warning is fine. The Docs list doesn't link `REVIEW.md` or explain what it is.

---

## Paths that will break in a homelab restructure

These hardcode `modules/nixos/optional/<homelab-module>.nix`, `hosts/homelab/alpha`, or homelab things living in core:
- `docs/homelab.md`: lines 10, 12, 21, 93, 109, 118, 136, 173, 228, 282, 305, 494, 570, 584. All `modules/nixos/optional/*` and `modules/nixos/core/{docker,sops,tailscale}.nix` references.
- `docs/adding-a-homelab-node.md:24` (`../hosts/homelab/alpha/default.nix`) and `:252` (`authentik.nix`).
- `docs/adding-a-host.md:63,91,97` (host paths), `:118` (table heading `modules/nixos/optional/`).
- `docs/secrets.md:132` (`modules/nixos/core/sops.nix`).
- `modules/nixos/optional/authentik.nix:17` (comment pointing to `docs/homelab.md`).
- `modules/nixos/optional/xyops.nix:119`: the plugin `notes` string contains the module path and is pushed into xyOps's UI. Moving the file changes it, which triggers a harmless plugin update.
- `hosts/homelab/alpha/default.nix:11-19` (`../../../modules/nixos/optional/...` imports).
- Homelab concepts in core: `homelab.dockerBridge` in `modules/nixos/core/docker.nix:7`, homelab secrets in `core/sops.nix`, and the NAS mount in `core/smb.nix`.
- Alpha-specific values inside "generic" modules: `publicHost = "alpha"` and `ingressIP` (`authentik.nix:13,18`), `--add-host=alpha:` (`arr.nix:51,169`, `homepage.nix:188`), `http://alpha:*` (`portainer.nix:61,70`, `xyops.nix:335`, `homepage.nix`), and `network: enp1s0` (`homepage.nix:133`). A second homelab node can't reuse these modules as-is, and adding-a-homelab-node.md doesn't say so.

## Prioritized fix list

1. **C1:** Run the curl probe on alpha. Correct the xyOps and File Browser trust claims in homelab.md, xyops.nix and filebrowser.nix, then fix the design.
2. **H9 / H8:** Bind FlareSolverr (and Gluetun `:8000`) to the bridge. Test removing `FIREWALL_OUTBOUND_SUBNETS`. Update homelab.md.
3. **H6:** Document the shared-age-key blast radius now. Plan per-node keys and split secrets.
4. **H7 / M7:** Rewrite the networking section: Docker publishes bypass the NixOS firewall, so the exposure list must be complete and accurate.
5. **H1 / H2 / H3 / H4 / M3:** Make adding-a-homelab-node.md work as written. Remove LXQt, use `reimage` with `--generate-hardware-config`, add the ssh alias step, and move `deploy.nodes` to step 1.
6. **H5 / M4 / M5:** Add an "after a reimage" checklist (Tailscale node and `ingressIP`, known_hosts, hash file perms, key ownership).
7. **M1 / M2 / M6 / L7:** Rewrite the README structure and dev sections, and replace the adding-a-host module tables.
8. **M9 / M11 / L8:** Delete `docs/superpowers/`, the orphaned `monitoring.nix` and `nautilus.nix` (or adopt them), and move or refresh REVIEW.md.
9. **M8 / M10:** Document the socket risk, the NAS and SSHFS mounts, and alpha's root SSH consumers.
10. Low and Nit items, during the restructure (update the paths listed above in the same PR).
