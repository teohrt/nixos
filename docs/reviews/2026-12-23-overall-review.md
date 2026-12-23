# Overall Review: 23 Dec 2026 (branch `homelab` @ `2dc5b02`)

Combines `2026-12-23-docs-review.md` (**D**) and `2026-12-23-structure-review.md` (**S**). I re-checked every Critical/High finding and every overlap against the code. I had no access to alpha, so anything that depends on runtime behaviour is marked **Unverified**. Baseline drvPaths match S exactly (re-evaluated: framework-16 `0d1wpm0w…`, my-thinkpad `kx7vnggr…`, alpha `0hbgfc31…`).

## Executive summary

1. The worst problem is the trust model on alpha. Most admin apps trust "whatever connects from `172.17.0.1`", and anything on the default bridge or the host connects from there. File Browser and Sonarr/Radarr/Prowlarr have **no source check at all**. The code confirms this; whether it can actually be exploited is Unverified.
2. alpha holds a workstation age private key, and every host declares every secret. A compromise of alpha therefore exposes all secrets plus the SSH key authorized on every host. Confirmed by eval.
3. Both reviewers are right about the layout. Homelab services sit in `optional/` next to workstation modules, and `core/` carries a NAS mount, GUI apps and a `homelab.*` option. S's plan moves files with pure `git mv` and keeps drvPaths identical, which makes it low-risk.
4. The docs have drifted badly. `adding-a-homelab-node.md` won't work as written (LXQt, hardware config, ssh alias, deploy node). The README misdescribes the builders.
5. The `nix-build-check` pre-push hook never evaluates alpha (`flake.nix:209`).
6. Recommended order: fix the pre-push hook, then the live exposures with only their security wording corrected, then the mechanical restructure, then secrets re-keying, then rewrite the docs against the final paths, then node-#2 refactors.

## Top risks

| # | Sev | Finding | Status | Evidence | Fix |
|---|-----|---------|--------|----------|-----|
| 1 | High (D said Critical) | Anything that reaches `172.17.0.1:<port>` is authenticated. xyOps trusts headers from the bridge IP. File Browser trusts the `X-Authentik-Username` and `X-Filebrowser-Role` headers from **any** source. The arr apps use `AUTH__METHOD=External` (no auth). qBittorrent whitelists `172.17.0.1/32`. Default-bridge containers, including qBittorrent, which torrent peers can reach, connect from `172.17.0.1` through docker-proxy. | Code: **Confirmed**. Exploit: **Unverified** | `xyops.nix:270-281,332`; `filebrowser.nix:13-20,27`; `arr.nix:19-21,49,94-95,106`; the `arr.nix:201-206` firewall comment itself relies on the source rewrite | Run D's curl probe, then probe `:8989/initialize.json`. Publish xyOps, File Browser and Portainer on `127.0.0.1` (nginx and `xyops-sync` run on the host; containers can't reach host loopback). Put the arr group on its own docker network and reach it through nginx on loopback. Correct the false comments (xyops.nix:270-273,353-356, filebrowser.nix:13) and homelab.md:271-273. |
| 2 | High | alpha holds a workstation age key, and every host gets all 16 secrets. The encrypted `secrets.yaml` is in alpha's store, so moving declarations alone does **not** protect anything on alpha. | **Confirmed** | `flake.nix:243`; `.sops.yaml:3-11`; `core/sops.nix:9-87`; eval shows identical `sops.secrets` names on alpha and framework-16; `core/default.nix:89` (one key authorized everywhere) | Give alpha its own recipient (ssh-to-age), split into `secrets/{common,workstation,homelab}.yaml`, stop copying the key in `reimage`, then **rotate** the workstation age key and every secret alpha could read. |
| 3 | Medium | FlareSolverr (`8191`) and Gluetun control (`8000`) are published on every interface. FlareSolverr is an unauthenticated SSRF into the bridge apps (row 1). | Code: **Confirmed**. Reach: **Unverified** | `arr.nix:107,175,208-212` | Bind both to `${dockerBridge}`. Move them to `firewall.interfaces.docker0`. Homepage reaches `:8000` through host-gateway, so that still works. |
| 4 | Medium | The Gluetun `FIREWALL_OUTBOUND_SUBNETS` carve-out is stale. It lets qBittorrent reach the whole tailnet without the VPN, and `tailscale0` is a trusted interface on every host, so that means every port on the workstations. | Code: **Confirmed**. Need for carve-out: **Unverified** | `arr.nix:121-122,106`; `tailscale.nix:27` | Test the WebUI through nginx with the carve-out removed, then delete it. Consider restricting `trustedInterfaces` to sshd and named ports. |
| 5 | Medium | `/etc/initial-password-hash` (SHA-512 crypt of the LUKS passphrase, which is also the root and trace password) is never removed and is created under the default umask. | Persistence: **Confirmed**. Mode on alpha: **Unverified** | `flake.nix:161-162,240-241` | Add `umask 077` / `chmod 600` in `reimage`. Use different secrets for LUKS and login. Fix the "discarded / nothing is stored" wording. |
| 6 | Medium | `ingressIP` is a hardcoded Tailscale IP. `ip_nonlocal_bind` hides a stale IP after a reimage. `publicHost`/`alpha` literals block node #2. | **Confirmed** | `authentik.nix:13,18,308`; `portainer.nix:22,31`; `xyops.nix:335`; `homepage.nix:13-124,133,188`; `arr.nix:51,169` | Add an after-reimage checklist now. Move the values to `homelab.{publicHost,ingressIP}` host options. The loopback ingress from row 1 makes it possible to drop `ingressIP` entirely by using distinct internal ports. |
| 7 | Medium | The pre-push hook evaluates only the workstations. | **Confirmed** | `flake.nix:209` (S cites :224, which is wrong) | Loop over `builtins.attrNames self.nixosConfigurations`. |
| 8 | Medium | `adding-a-homelab-node.md` can't be followed: LXQt, a placeholder hardware.nix without `--generate-hardware-config`, no ssh alias for the new host, `deploy.nodes` added only after deploy, and a hand-copied zsh-only `reimage`. | **Confirmed** | doc :3,32-38,89-104,121; `ssh.nix:21-35`; `flake.nix:183-190,246-250` | Rewrite in Phase 4 (below). |
| 9 | Medium | Docs present the NixOS firewall as the control on Docker-published ports. Docker DNAT goes through FORWARD, and the iptables backend has no forward filter. | **Confirmed** (config: `nftables.enable=false`). Current exposure is the same either way, because every published port is also in `allowedTCPPorts`. | homelab.md:105,586-591 | Doc fix: "restrict by binding the publish address". Drop the redundant `allowedTCPPorts` entries, including authentik.nix's protected ports, since nginx binds only the tailnet IP and `tailscale0` is already trusted. |
| 10 | Medium | Homepage has the docker socket (`:ro` is meaningless on a socket), listens on `0.0.0.0:3000`, and sets `ALLOWED_HOSTS=*`. | **Confirmed** | `homepage.nix:174,176,186` | Put a docker-socket-proxy in front of it limited to read endpoints, or bind it to the bridge or tailnet. Fix homelab.md:291. |
| 11 | Low | `mount-alpha-data` logs in as `root@alpha` with `StrictHostKeyChecking=no`. | **Confirmed** | `mount-alpha-data.nix:23-25` | Pin alpha's host key (`programs.ssh.knownHosts`). |
| 12 | Low | `expressvpn.ovpn` is tracked and contains a `BEGIN RSA PRIVATE KEY` block. `monitoring.nix` commits a Grafana `secret_key`. | **Unverified** whether the ovpn key is ExpressVPN's generic shared one, and whether the GitHub repo is public | `expressvpn.ovpn:50`; `monitoring.nix:178` | Owner to confirm (Q8). Delete monitoring.nix. |

## Consolidated findings by theme

### Security
- **Bridge trust boundary (row 1).** Merges D-C1 and D-H9, and widens them. D only covered xyOps and File Browser. The arr apps and qBittorrent are equally open: External auth, plus the whitelist covering exactly the address every container appears as. Severity correction: trace is in `docker` (`core/default.nix:83`), so the "unprivileged host user" vector in D is moot (no such user exists). The realistic path is a container compromise, for example qBittorrent by a peer. That needs a first-stage exploit, so I rate it High, not Critical. D's suggested fix of "a dedicated docker network for nginx-to-app traffic" doesn't work as written, because nginx runs on the host and not in a container. Publishing on loopback is the workable form.
- **Secrets distribution (row 2).** Merges D-H6, S-H2, D-L4 and D-L5. Both reviews treat "move declarations into modules" (S step 10) as a fix. It only hides the files from `/run/secrets`. Isolation needs per-role files, alpha's own recipient, removing the workstation key from alpha, and rotation.
- **Exposure surface (rows 3, 4, 9, 10).** Merges D-H7, D-H8, D-H9, D-M7 and D-M8. Per homelab.md:589, alpha is a libvirt VM (`hardware.nix:9` qemu-guest, `/dev/vda`), so for now "LAN" means the hypervisor's NAT network. Exposure grows the day it moves to physical hardware (Q11).
- **Reimage hygiene (rows 5, 6).** Merges D-H5, D-M4 and D-M5. The age key copied through `--extra-files` without `--chown` is probably root-owned on alpha (Unverified). That stops mattering once alpha gets its own key.

### Structure
Both reviews agree, and I adopt S's target tree with the amendments below.
- Homelab services and disko move to `modules/nixos/homelab/{services/,disko.nix}`. Workstation modules move to `modules/nixos/workstation/`. Confirmed: `hosts/homelab/alpha/default.nix:11-19` reaches into `optional/`.
- `core/` gets trimmed. `smb.nix` becomes `optional/zach-nas.nix` (S-H3, D-M10). Move the GUI packages and `home-manager` out of `base-tools.nix:13-23` (S-M3, D-L7). Move the `homelab.dockerBridge` option out of `core/docker.nix:7` (S-M2). Make the groups (`core/default.nix:80-84`) and `nh.flake` (:35, which evals on alpha to a path that probably doesn't exist there) role-specific.
- Role logic moves out of `flake.nix`. `mkHomelabHost` hardcodes `users.users.trace` (`flake.nix:162`; S-M4, D-L9). `enableHomeManager ? true` is inverted (:103). `themes.nix` is a plain function under `home/` (:88). **Amendment:** also move the root-SSH block from `hosts/homelab/alpha/default.nix:26-30` into `homelab/default.nix` (D-N3).
- Collapse the home-manager `core`/`optional` split (S-M6). Confirmed: home `core` holds only `home.*` plus btop.
- The service catalogs in authentik.nix:38-73 and homepage.nix:9-100 are duplicated (S-M7). Defer this until node #2.
- `deploy.nodes` is hand-written (S-M5, D-H4). Generate it.

### Documentation
- **Broken procedures:** row 8 (D-H1 to H4, D-M3, S-M8).
- **Wrong reference material:** the README builders and layers (D-M2, S-M8; README.md:24-29); the adding-a-host tables (D-M1; also `networking.nix` is described as iwd/networkd but is NetworkManager, :123); secrets.md's missing admin key and missing `sops.templates` (D-L3, D-L4).
- **False security claims:** rows 1, 4, 5, 9, 10. Fix these *now*, separately from the rewrite.
- **Missing topics:** the dev tooling (devShell, hooks, `reimage`; D-M6); storage and mounts (D-M10); an after-reimage checklist (D-H5).
- **Stale artifacts:** `REVIEW.md` (D-L8, S-L2). `docs/superpowers/` is gitignored (`.gitignore:16`), so it exists only locally, and it is superseded (D-M9).
- **Paths that break in the restructure:** see D's list. Confirmed self-references at `xyops.nix:119` (a runtime string, which changes alpha's drv) and `authentik.nix:17`.

### Tooling/CI
- Pre-push skips alpha (row 7).
- The `.luarc.json` shellHook path is relative to `$PWD` and changes with the home move (`flake.nix:256`; S-N1).
- Nothing runs `nix flake check`. `deployChecks` exist (`flake.nix:194`) but no hook runs them.
- `reimage` has no `--generate-hardware-config`, no `umask`, and no `--chown` (`flake.nix:236-250`).

### Dead code
- `monitoring.nix` (1,791 lines, contains a hardcoded Grafana key, and its port 9090 collides with Authentik's `uiPort`) and `nautilus.nix` are unimported. Confirmed by grep. Delete both (D-M11, S-M1).

## Disagreements and resolutions

| Topic | D | S | Resolution |
|-------|---|---|------------|
| Header-trust severity | Critical | None (out of scope) | **High.** Impact is critical, but it needs a container compromise first. Expanded to the arr apps and qBittorrent. |
| `smb.nix` severity | Medium | High | **Medium.** It's coupling and noise, with no security impact beyond NAS creds sitting on all hosts. |
| Docs timing | Fix paths "in the same PR" as the restructure | Docs last (step 13) | **Split.** Correct false security claims immediately, as small edits. Do the full rewrite after the moves, so the module tables are written once against final paths. |
| Secrets fix | Per-node key plus split | Scope declarations now, key later | Scoping is cosmetic for alpha (see Security). Treat key split plus rotation as the real fix, in one phase right after the moves. |
| `ingressIP` fix | Derive at runtime or pin | Host option with no default | Host option now (no drv change), plus the checklist. Prefer the loopback-ingress redesign, which can remove the IP entirely. |
| Citations | `portainer.nix:61,70` | `flake.nix:224`, `:240-242` | Actual lines are `portainer.nix:22,31` (S correct), `flake.nix:209` and `:241-244`. The substance stands in both. |

## Missed by both
1. Moving secret declarations doesn't reduce alpha's access while it holds a workstation key. Rotation is required after the split (row 2).
2. Sonarr, Radarr and Prowlarr are fully unauthenticated on the bridge (`arr.nix:49`). FlareSolverr SSRF could likely read `/initialize.json` (API key). Unverified.
3. `tailscale0` is a trusted interface on every host (`tailscale.nix:27`). Combined with the Gluetun carve-out, a compromised qBittorrent can reach every port on the workstations over the tailnet.
4. `authentik.nix` opens the protected ports in `allowedTCPPorts` even though nginx binds only the tailnet IP (`authentik.nix:179-182`). This is redundant and misleading.
5. alpha is a VM on libvirt NAT (`hardware.nix:9`, `/dev/vda`), so today's "LAN exposure" is limited to the hypervisor. That assumption needs writing down.
6. `expressvpn.ovpn:50` holds a private key in a repo with a GitHub remote. The repo's visibility is unknown.
7. The `trace` user is in the `docker` group on all hosts, which is root without sudo. That's fine on workstations if intended, but it's worth stating.

## Action plan

**Phase 0: guard rails (one commit).**
- Fix `nix-build-check` to loop over all `nixosConfigurations` (`flake.nix:209`).
- Snapshot drvPaths with S's `verify` script.
- Verify: `git push --dry-run` triggers the hook and evaluates alpha. `nix flake check --no-build` passes.

**Phase 1: live exposures and false security claims (owner runs the probes on alpha).**
1. Probes: D-C1's curl against `:5522` and `:8082`; `curl 172.17.0.1:8989/initialize.json` from a container; `stat /etc/initial-password-hash`; `ls -l ~trace/.config/sops/age/keys.txt`.
2. Bind FlareSolverr and Gluetun `:8000` to the bridge, and move their firewall entries to `docker0`.
3. Remove `FIREWALL_OUTBOUND_SUBNETS` after testing the WebUI through nginx.
4. Publish xyOps, File Browser and Portainer on `127.0.0.1` and point the nginx upstreams and `xyops-sync` there. Plan the arr network split.
5. In `reimage`, add `umask 077`, and add `--chown /home/trace 1000:100` if it's still needed.
6. Correct the security wording only, in homelab.md (:271-273, :291, :333-339, :499-500, :586-591, :606-609, :627-629), xyops.nix:270-273,353-356 and filebrowser.nix:13.
- Verify: `dry` on all hosts, `deploy .#alpha`, re-run the probes and expect 401/connection refused. Homepage widgets and Prowlarr→FlareSolverr still work.

**Phase 2: mechanical restructure (S steps 1-9, 11-12, one commit each).**
- Order: delete dead code; `REVIEW.md` → `docs/reviews/2026-08-19-code-review.md`; homelab services; xyops self-path; workstation bundle; zach-nas (after Q1); home collapse; Stylix module; homelab role module (plus root-SSH from D-N3 and `${username}`); trim core; generated `deploy.nodes`.
- Verify: `diff <(verify) drv.before` is empty except at the expected-change steps (4: alpha; 9: workstations lose `bip`; 11: alpha). Use `nix-diff` at each of those. Deploy alpha only after steps 4 and 11.

**Phase 3: secrets re-key (needs Q2 and Q4).**
- Move each `sops.secrets.*` into the module that uses it (S step 10).
- Add `secrets/{common,workstation,homelab}.yaml` with per-file `creation_rules`.
- Add alpha's ssh-to-age recipient and set `sops.age.sshKeyPaths`.
- Remove the key copy from `reimage` and delete `keys.txt` on alpha.
- Rotate the workstation age key and every secret alpha held that it shouldn't (GitHub keys, `tailscale_ssh_private_key`, or issue alpha a separate key).
- Verify: eval shows workstations have no `authentik_*`/`romm_*`, and alpha has no GitHub keys. On alpha, `sops -d secrets/workstation.yaml` fails. The services come up after deploy.

**Phase 4: docs rewrite against final paths.**
- README: structure from the final tree, the builders, and a Development section.
- adding-a-host: replace the tables with the bundles plus `ls`.
- adding-a-homelab-node: headless; `nix develop && reimage`; `--generate-hardware-config`; an ssh alias step, or a `Host *` tailnet match; deploy node generated.
- homelab.md: exposure model, storage and mounts, after-reimage checklist, dedupe against the node guide (D-N4).
- secrets.md: per-role files, `sops.templates`, the admin-key decision.
- Delete `docs/superpowers/` (local only).
- Low and Nit items from D.
- Verify: `grep -rn 'optional/\|core/smb\|assets/\|themes.nix\|home/core\|LXQt' docs README.md modules hosts flake.nix` returns nothing stale. Every path named in the docs exists.

**Phase 5: node-#2 readiness (only when it's planned; Q3).**
- Add the `homelab.{publicHost,ingressIP}` options, or finish the loopback ingress and drop `ingressIP`.
- Add the `homelab.ingress`/`dashboard` registry (S-M7).
- Parametrize `mount-alpha-data` and pin the host key.
- Optionally add `homelab.services.<x>.enable` (S-L6).
- Verify: alpha's drv is identical with defaults, and a stub `beta` host evaluates.

## Open questions for the owner
1. Do the workstations use `/mnt/zach_nas`, or does only xyOps on alpha? This decides who imports `zach-nas.nix`.
2. Should alpha hold the GitHub SSH keys and `tailscale_ssh_private_key`? The verify step in `adding-a-homelab-node.md:135` assumes so.
3. Will node #2 replicate alpha or run different services? If different, M7 and the single-Authentik-ingress question become urgent.
4. Are you OK with a per-node age key, re-encrypting, and rotating the workstation age key plus the affected secrets?
5. Do you want explicit per-host imports, or `enable`-gated services with auto-import?
6. Should large assets (the 5.9 MB gif) be co-located with their module or kept in `assets/`?
7. Should alpha keep `nh`, or is deploy-rs the only deploy path?
8. Is `github.com:teohrt/nixos` public? That affects `expressvpn.ovpn`'s key, the Grafana key in history, the personal email (`authentik.nix:246`) and the tailnet IP.
9. Should there be an offline admin/backup age key (secrets.md describes one, `.sops.yaml` has none), or does recovery rely on workstation keys?
10. Should any design rationale from `docs/superpowers/` survive as a tracked decisions note, or delete all of it?
11. Will alpha stay a libvirt VM (`192.168.122.0/24`) or move to bare metal on the LAN? This changes what the "Open" ports expose.
12. Do you accept the loopback-ingress redesign for xyOps, File Browser and Portainer, and a dedicated `arr` network? It changes how containers address each other (`alpha:<port>` in the in-app settings).
