# Structure Review: 23 Dec 2026

Branch `homelab` @ `2dc5b02`. Adversarial review of layout, cohesion, coupling and scaling. I made no changes to the repo apart from this file.

## Summary verdict

The `hosts/` split by role is right. The `modules/` split is not. "core" and "optional" describe how a module gets imported, not what it is for. The result:

- `modules/nixos/optional/` holds 9 homelab services, the homelab disk layout, 11 workstation modules and 2 dead files.
- `core/` (every host) holds a third-party NAS mount, GUI apps, a `homelab.*` option, and every host's secrets.
- Role logic lives inline in `flake.nix` instead of in role modules.
- Homelab modules hardcode the node name `alpha` and its Tailscale IP, so adding a second node means editing service modules, not just adding a host.

The fix is to replace `optional/` with role directories (`workstation/`, `homelab/`) and keep `optional/` only for modules that really are opt-in for any role. A trial run in a scratch clone showed this can be done with pure `git mv` steps that leave the `drvPath` unchanged (details below), so the move is low-risk and easy to check.

Current state: all three hosts pass `nix build ... --dry-run`. Baseline drvPaths:

```
framework-16  /nix/store/0d1wpm0w2yd1kp2iwwrmnshfk3891kh2-nixos-system-framework-16-26.05.20261006.b253099.drv
my-thinkpad   /nix/store/kx7vnggr1zkjwvllv4gv10m708snbn2j-nixos-system-my-thinkpad-26.05.20261006.b253099.drv
alpha         /nix/store/0hbgfc31pyy0svkga7c5mqkpzbbjmp94-nixos-system-alpha-26.05.20261006.b253099.drv
```

Trial in a scratch clone: I moved the 9 homelab services to `modules/nixos/homelab/services/`, `disko.nix` to `modules/nixos/homelab/`, and `homepage` plus its gif into a co-located directory, then fixed the imports. alpha and framework-16 drvPaths came out **byte-identical**. Store paths of `${./file}` depend on the file's basename and content, not its location, and nothing reads `self`'s revision.

## Findings

### Critical

None.

### High

**H1. Homelab services are mixed into a bucket shared with workstations.**
- Evidence: `modules/nixos/optional/` holds `arr`, `authentik`, `filebrowser`, `homepage`, `immich`, `jellyfin`, `portainer`, `romm`, `xyops` and `disko` next to `desktop`, `steam`, `wine`, `kvm`, `vpn` and the others.
- alpha reaches them by climbing the tree: `hosts/homelab/alpha/default.nix:11-19` (`../../../modules/nixos/optional/*.nix`).
- Nothing on disk shows which modules belong to which role. You have to read `optional/workstation.nix` and alpha's imports to work it out.
- Fix: create `modules/nixos/homelab/services/` and `modules/nixos/workstation/` (see the target tree).

**H2. Every host gets every secret.**
- `modules/nixos/core/sops.nix:9-87` declares all 16 secrets in `core`. Checked by eval: `framework-16` and `alpha` have identical `config.sops.secrets` names.
- So both laptops decrypt `authentik_*`, `immich_db_password`, `portainer_*` and `romm_*`, and alpha decrypts both GitHub SSH keys.
- It gets worse: `.sops.yaml:3-5` has recipients for the two workstations only, and `reimage` copies a workstation's age private key onto the server (`flake.nix:240-242`, `docs/adding-a-homelab-node.md:99-101`). Compromising alpha exposes every secret.
- Structural fix, now: each service module declares its own `sops.secrets.*`, and `core/sops.nix` keeps only `defaultSopsFile`, `age.keyFile` and secrets every host needs (`tailscale_auth_key`).
- Follow-up: give alpha its own age recipient (e.g. `ssh-to-age` from its host key) and split into `secrets/{common,workstation,homelab}.yaml` with per-file `creation_rules`.

**H3. `core/smb.nix` is not core.**
- `modules/nixos/core/smb.nix:3-35` mounts "Zach's NAS" on every host, with `Restart=on-failure` and a burst of 15 restarts.
- Its only documented consumer is alpha's xyOps mirror jobs (`docs/homelab.md:188`, `xyops.nix:310` example `/mnt/zach_nas`).
- The file is named after the protocol, not its purpose.
- Fix: move it to `modules/nixos/optional/zach-nas.nix`, import it explicitly from the hosts that need it, and move its 2 secrets with it.

**H4. Node identity is hardcoded in reusable service modules, which blocks node #2.**
- `authentik.nix:13`: `publicHost = "alpha"`.
- `authentik.nix:18`: `ingressIP = "100.105.249.43"`, a Tailscale IP literal inside a service module.
- `portainer.nix:22,31`: `http://alpha:...`.
- `homepage.nix:13-100`: 14 `http://alpha:<port>` links.
- `arr.nix:25,51,169`: `--add-host=alpha:host-gateway`.
- `xyops.nix:335`: `XYOPS_base_app_url = "http://alpha:..."`.
- Fix:
  - Add `homelab.publicHost` (default `config.networking.hostName`) and `homelab.ingressIP` (no default, set in `hosts/homelab/<node>/default.nix`) to `modules/nixos/homelab/options.nix`.
  - Replace the literals.
  - The `--add-host=alpha` alias can stay a fixed name such as `--add-host=host:host-gateway`, but that needs the in-app settings changed (`docs/adding-a-homelab-node.md` wave 2/3 uses `alpha`), so leave it for last.

### Medium

**M1. Dead code: 1,800 lines.**
- `modules/nixos/optional/monitoring.nix`: 1,791 lines, unimported since `37f0a65` ("remove grafana service").
- `modules/nixos/optional/nautilus.nix`: unimported since `1e395c7` ("replace nautilus for thunar").
- Neither is referenced by any doc.
- Fix: `git rm` both. They stay in git history.

**M2. A `homelab.*` option is declared in role-agnostic core.**
- `modules/nixos/core/docker.nix:7-11` declares `options.homelab.dockerBridge`.
- All 5 consumers are homelab services (`arr.nix:22`, `authentik.nix:20`, `filebrowser.nix:27`, `portainer.nix:8`, `xyops.nix:18`).
- Fix: move the option and `daemon.settings.bip` to `modules/nixos/homelab/options.nix`, and leave `core/docker.nix` as plain socket-activated Docker.
- Workstation `daemon.json` loses `bip`, which is the same value as Docker's default. That is an expected drv change.

**M3. Core ships workstation packages and settings to the headless server.**
- `core/base-tools.nix:13-23` puts `vlc`, `qbittorrent`, `localsend` and `home-manager` on alpha. alpha runs qBittorrent in a container and has no home-manager.
- The LocalSend firewall rule is in `optional/localsend.nix` (workstation only) while the package is in core: one concern split across two roles.
- `core/default.nix:80-84` adds `networkmanager` and `video` groups on alpha.
- `core/default.nix:35`: nh points at `/home/trace/Dev/other/nixos` on alpha, where the repo is presumably not cloned.
- Fix: move these into `workstation/system-apps.nix` (or `workstation/localsend.nix`). Make the groups and `nh.flake` role-specific.

**M4. Role logic lives in `flake.nix` instead of role modules.**
- `flake.nix:156-164`: mkHomelabHost's inline module hardcodes `users.users.trace` instead of `${username}`.
- `flake.nix:100,113-127`: `enableHomeManager ? true` defaults to on in the base builder, but home-manager is workstation-only. The flag is inverted from reality.
- `flake.nix:88,137-138`: `modules/home/themes.nix` is NixOS-level Stylix config, imported as a plain function (`{ pkgs }:`), not a module, and lives under `home/`.
- Fix:
  - Role bundles become `modules/nixos/{workstation,homelab}/default.nix`. These may `imports = [ inputs.disko.nixosModules.disko ]` and `inputs.stylix.nixosModules.stylix`, which works because `inputs` is in `specialArgs`.
  - The builders become thin.
  - `themes.nix` becomes `modules/nixos/workstation/stylix.nix`.
  - Home-manager wiring moves into `mkWorkstationHost`.

**M5. Host lists are hand-maintained, and alpha is missing from the pre-push check.**
- `flake.nix:224` evaluates only `framework-16 my-thinkpad`, so a homelab-breaking commit passes pre-push.
- `flake.nix:183-190` adds `deploy.nodes` by hand for each node.
- Fix: loop over `builtins.attrNames self.nixosConfigurations`, and generate `deploy.nodes` from a `homelabHosts` attrset that also feeds `nixosConfigurations`.

**M6. The home-manager `core`/`optional` split carries no meaning.**
- Home-manager exists only on workstations.
- `modules/home/core/default.nix` is 11 lines (`home.*`, btop).
- `modules/home/optional/workstation.nix` imports every file in `optional/`, so every HM host gets everything.
- Fix: collapse into `modules/home/default.nix`, which contains the old core and imports `apps/`, `desktop/` and so on.

**M7. Service catalogs are duplicated across modules.**
- `authentik.nix:38-73` lists every protected app and port, which belong to other modules.
- `homepage.nix:9-100` lists every app, port and description.
- Adding a service means editing 3 files, and authentik has to run on the same node as every protected app (upstream is the local bridge).
- Fix (refactor, not a move): each service module sets `homelab.ingress.<name> = { port; extraConfig; }` and `homelab.dashboard.<group>.<name> = {...}`. authentik and homepage read those. Do it before node #2 if services will be split across nodes.

**M8. Docs have drifted from the code, which hurts discoverability.**
- `README.md:26`: says home/core has "notifications, power menu, screensaver". It has btop.
- `README.md:29`: mkHomelabHost "adds SSH only". It adds disko and initial passwords.
- `docs/adding-a-host.md:118-145`:
  - lists `docker.nix` and `sops.nix` as optional;
  - lists nonexistent `waybar.nix`, `wallpaper.nix`, `hyprlock.nix`;
  - describes `networking.nix` as iwd/networkd, when it is NetworkManager.
- `docs/adding-a-homelab-node.md:3` and `docs/adding-a-host.md:79`: claim LXQt. alpha has `services.xserver.enable = false`.
- `docs/adding-a-homelab-node.md:135`: verification step checks for a GitHub key on the server.

### Low

**L1. `assets/` has one consumer per file, reached through deep relative paths.**
- `homepage.nix:3` uses `../../../assets/mountain-clouds.gif` (5.9 MB). `hypridle.nix:32` uses `../../../../assets/screensaver.txt`.
- Fix: co-locate them, as `vpn.nix` already does with `expressvpn.ovpn`. Tested: drvPath is unchanged.
- **Do not** use `"${inputs.self}/assets/..."` to "fix" relative depth. The string carries the context of the whole flake source, so the drv changes on every commit and forces a rebuild every time.

**L2. `REVIEW.md` is a stale review artifact at the repo root.**
- Its "docker group" item is moot now that `docker.nix` is core.
- Fix: move it to `docs/reviews/2026-08-19-code-review.md`.

**L3. The ExpressVPN secret is used by two roles but declared once, and referenced by a hardcoded path.**
- Used by both `workstation/vpn.nix:35` (hardcoded `/run/secrets/expressvpn_credentials`) and `arr.nix:75`.
- Fix: declare `sops.secrets.expressvpn_credentials.mode = "0400"` in both modules (identical definitions merge), and use `config.sops.secrets.expressvpn_credentials.path` in `vpn.nix`.

**L4. Self-referencing path strings go stale on any move.**
- `xyops.nix:119` puts "modules/nixos/optional/xyops.nix" in a runtime plugin note.
- `vpn.nix:9` has a comment path.
- Update them in a separate commit: the `xyops.nix` edit changes alpha's drv.

**L5. A workstation module is hardwired to a single homelab node.**
- `optional/mount-alpha-data.nix:23-26`: `root@alpha`, `StrictHostKeyChecking=no`.
- Fine for one node. Turn it into a function or option when node #2 arrives.

**L6. Homelab services cannot be auto-imported.**
- Service modules have no `enable` gate: importing a module turns the service on.
- Auto-import (import-tree, haumea) would therefore start every service on every node.
- Keep explicit per-host imports (they are the deployment manifest), or convert to `homelab.services.<x>.enable` first.

### Nit

- **N1.** `flake.nix:256`: shellHook writes `.luarc.json` relative to `$PWD`. It is gitignored, which is fine, but use `"$(git rev-parse --show-toplevel)/…"`. Its path must change when the home tree moves.
- **N2.** `hyprland.yml` and `selene.toml` at the root are legitimate: selene looks up the `std` file in the current directory. Keep them and add a comment in `selene.toml` saying so. `base: lua51` vs the Lua 5.4 runtime is still open from `REVIEW.md`.
- **N3.** The `optional` name: after the move, keep it only for opt-in modules that work in any role (`zach-nas.nix`). Role-bundled modules are not "optional".
- **N4.** `disko.nix:1`'s own comment admits it is homelab-only. Moving it to `homelab/` makes the comment unnecessary.

## Proposed target tree

```
.
├── flake.nix                      # inputs, thin mk*Host, nixosConfigurations, deploy (generated), checks, devShell
├── flake.lock
├── .envrc  .gitignore  .sops.yaml
├── selene.toml  hyprland.yml      # selene requires std file in cwd
├── README.md
├── docs/
│   ├── adding-a-host.md
│   ├── adding-a-homelab-node.md
│   ├── homelab.md
│   ├── secrets.md
│   └── reviews/
│       ├── 2026-08-19-code-review.md        # was REVIEW.md
│       └── 2026-12-23-structure-review.md
├── hosts/
│   ├── workstations/
│   │   ├── framework-16/{default,hardware}.nix
│   │   └── my-thinkpad/{default,hardware}.nix
│   └── homelab/
│       └── alpha/{default,hardware}.nix     # imports ../../../modules/nixos/homelab/services/*; sets disk device, ingressIP
├── modules/
│   ├── nixos/
│   │   ├── core/                            # every host
│   │   │   ├── default.nix                  # nix settings, boot, user, shell, locale
│   │   │   ├── base-tools.nix               # CLI only
│   │   │   ├── docker.nix                   # plain docker, no homelab.* option
│   │   │   ├── sops.nix                     # defaultSopsFile, keyFile, common secrets only
│   │   │   └── tailscale.nix
│   │   ├── workstation/                     # role bundle (mkWorkstationHost)
│   │   │   ├── default.nix                  # was optional/workstation.nix
│   │   │   ├── stylix.nix                   # was modules/home/themes.nix (now a module)
│   │   │   ├── desktop.nix
│   │   │   ├── kvm.nix
│   │   │   ├── localsend.nix                # package + firewall together
│   │   │   ├── mount-alpha-data.nix
│   │   │   ├── networking.nix
│   │   │   ├── privacy.nix
│   │   │   ├── steam.nix
│   │   │   ├── system-apps.nix              # + vlc, qbittorrent, home-manager from core
│   │   │   ├── thunar.nix
│   │   │   ├── wine.nix
│   │   │   └── vpn/
│   │   │       ├── default.nix              # was optional/vpn.nix
│   │   │       └── expressvpn.ovpn
│   │   ├── homelab/                         # role bundle (mkHomelabHost)
│   │   │   ├── default.nix                  # imports disko input + ./disko.nix + ./options.nix; initial password files
│   │   │   ├── options.nix                  # homelab.dockerBridge (+ publicHost, ingressIP)
│   │   │   ├── disko.nix
│   │   │   └── services/                    # imported per node, explicitly
│   │   │       ├── arr.nix
│   │   │       ├── authentik.nix
│   │   │       ├── filebrowser.nix
│   │   │       ├── immich.nix
│   │   │       ├── jellyfin.nix
│   │   │       ├── portainer.nix
│   │   │       ├── romm.nix
│   │   │       ├── xyops.nix
│   │   │       └── homepage/
│   │   │           ├── default.nix
│   │   │           └── mountain-clouds.gif  # was assets/
│   │   └── optional/                        # opt-in, any role
│   │       └── zach-nas.nix                 # was core/smb.nix
│   └── home/                                # home-manager, workstation-only
│       ├── default.nix                      # was core/default.nix + optional/workstation.nix imports
│       ├── claude-mcp.nix
│       ├── ssh.nix
│       ├── user-apps.nix
│       ├── apps/{browser-chooser,claude-desktop,firefox,kitty,obsidian,slack,spicetify,vscode}.nix
│       └── desktop/
│           ├── hyprland.nix
│           ├── hyprland/*.lua
│           ├── hypridle/
│           │   ├── default.nix              # was desktop/hypridle.nix
│           │   └── screensaver.txt          # was assets/
│           ├── noctalia.nix
│           ├── noctalia-plugins/privacy/{panel.luau,plugin.toml,widget.luau}
│           └── walker.nix
└── secrets/
    ├── .gitkeep
    └── secrets.yaml                         # later: common/workstation/homelab split (open question 4)
```

Removed: `assets/`, `REVIEW.md`, `modules/nixos/optional/{monitoring,nautilus,workstation,disko,vpn}.nix` (moved or deleted), `modules/nixos/core/smb.nix`, `modules/home/{core,optional}/`, `modules/home/themes.nix`.

Deliberately **not** proposed:
- A separate `profiles/` or `roles/` layer: `modules/nixos/{workstation,homelab}/default.nix` already are the roles.
- `lib/`: `flake.nix` is 271 lines. Split it only if node #2 adds much more.
- Auto-import: see L6.

## Migration plan

Each step is one commit. Before evaluating, run `git add -A`: flakes ignore untracked files, but `git mv` stages for you.

Verification script, using the baseline above:

```sh
verify() {
  for h in framework-16 my-thinkpad alpha; do
    printf '%-13s ' "$h"
    nix eval --raw ".#nixosConfigurations.$h.config.system.build.toplevel.drvPath"; echo
  done
}
dry() { for h in framework-16 my-thinkpad alpha; do nix build ".#nixosConfigurations.$h.config.system.build.toplevel" --dry-run || echo "FAIL $h"; done; }
verify > /tmp/drv.before   # once, at the start; re-snapshot after each "expected change" step
```

"Identical" below means `diff <(verify) /tmp/drv.before` is empty. Where a change is expected, check it with `nix run nixpkgs#nix-diff -- <old.drv> <new.drv>` and confirm only the intended difference.

1. **Delete dead code.** `git rm modules/nixos/optional/{monitoring,nautilus}.nix`. Expect: identical.

2. **Move the review artifact.** `git mv REVIEW.md docs/reviews/2026-08-19-code-review.md`. Expect: identical.

3. **Move homelab services.** Tested in a scratch clone: identical.
   ```sh
   mkdir -p modules/nixos/homelab/services/homepage
   for f in arr authentik filebrowser immich jellyfin portainer romm xyops; do
     git mv modules/nixos/optional/$f.nix modules/nixos/homelab/services/$f.nix; done
   git mv modules/nixos/optional/homepage.nix modules/nixos/homelab/services/homepage/default.nix
   git mv assets/mountain-clouds.gif modules/nixos/homelab/services/homepage/
   git mv modules/nixos/optional/disko.nix modules/nixos/homelab/disko.nix
   ```
   - `homepage/default.nix:3`: `../../../assets/mountain-clouds.gif` becomes `./mountain-clouds.gif`.
   - `hosts/homelab/alpha/default.nix:11-19`: `../../../modules/nixos/optional/X.nix` becomes `../../../modules/nixos/homelab/services/X.nix` (homepage becomes `.../services/homepage`).
   - `flake.nix:159`: becomes `./modules/nixos/homelab/disko.nix`.
   - Expect: identical.

4. **Fix the self-referencing path strings.**
   - `xyops.nix:119`: becomes `modules/nixos/homelab/services/xyops.nix`.
   - `workstation/vpn` comment: done in step 5.
   - Expect: **alpha changes** (plugin JSON only). The other two stay identical.

5. **Move the workstation bundle.**
   ```sh
   mkdir -p modules/nixos/workstation/vpn
   git mv modules/nixos/optional/workstation.nix modules/nixos/workstation/default.nix
   for f in desktop kvm localsend mount-alpha-data networking privacy steam system-apps thunar wine; do
     git mv modules/nixos/optional/$f.nix modules/nixos/workstation/$f.nix; done
   git mv modules/nixos/optional/vpn.nix modules/nixos/workstation/vpn/default.nix
   git mv modules/nixos/optional/expressvpn.ovpn modules/nixos/workstation/vpn/
   ```
   - `workstation/default.nix`: change the `./vpn.nix` import to `./vpn`.
   - `flake.nix:139`: becomes `./modules/nixos/workstation`.
   - Update the path in the `vpn/default.nix:9` comment.
   - Expect: identical.

6. **Move the zach-nas mount** (decide open question 1 first).
   - `git mv modules/nixos/core/smb.nix modules/nixos/optional/zach-nas.nix`.
   - Remove `./smb.nix` from `core/default.nix:6`.
   - Move the `zach_nas_smb_*` secret declarations from `core/sops.nix:32-38` into `zach-nas.nix`.
   - Add `../../../modules/nixos/optional/zach-nas.nix` to every host that keeps it.
   - Expect: identical if it is imported on all 3 hosts. Otherwise the hosts that dropped it change.

7. **Collapse the home tree and co-locate the screensaver.**
   ```sh
   git mv modules/home/core/default.nix modules/home/default.nix
   for p in apps desktop claude-mcp.nix ssh.nix user-apps.nix; do git mv modules/home/optional/$p modules/home/$p; done
   mkdir -p modules/home/desktop/hypridle
   git mv modules/home/desktop/hypridle.nix modules/home/desktop/hypridle/default.nix
   git mv assets/screensaver.txt modules/home/desktop/hypridle/
   ```
   - Merge the import list from `modules/home/optional/workstation.nix` into `modules/home/default.nix` (minus the `optional/` prefix; `./desktop/hypridle.nix` becomes `./desktop/hypridle`), then `git rm` it.
   - `hypridle/default.nix:32`: becomes `${./screensaver.txt}`.
   - `flake.nix:120`: `./modules/home/core` becomes `./modules/home`.
   - `flake.nix:141`: change `hmImports` to `[ ]`.
   - `flake.nix:256`: becomes `modules/home/desktop/hyprland/.luarc.json`.
   - `rmdir assets modules/home/optional modules/home/core`.
   - Expect: identical.

8. **Turn Stylix into a NixOS module.**
   - `git mv modules/home/themes.nix modules/nixos/workstation/stylix.nix`.
   - Rewrite it as `{ pkgs, inputs, ... }: { imports = [ inputs.stylix.nixosModules.stylix ]; stylix = { ... }; }`.
   - Add `./stylix.nix` to `workstation/default.nix`.
   - Delete `themeConfig` (`flake.nix:88`) and `flake.nix:137-138`.
   - Expect: identical. If it differs, the cause is the flake-level `pkgs` vs the module `pkgs` instance; check with nix-diff.

9. **Build the homelab role module.**
   - Create `modules/nixos/homelab/default.nix`:
     - imports `inputs.disko.nixosModules.disko`, `./disko.nix` and `./options.nix`;
     - holds the `hashedPasswordFile` lines from `flake.nix:160-163`, using `${username}`.
   - Create `options.nix`: move `options.homelab.dockerBridge` and `virtualisation.docker.daemon.settings.bip` out of `core/docker.nix`.
   - `mkHomelabHost`'s `nixosExtraModules` becomes `[ ./modules/nixos/homelab ]`.
   - Expect: alpha identical. **Workstations change**: `daemon.json` loses `bip`.

10. **Scope secrets to their modules.**
    - Move each service's `sops.secrets.*` from `core/sops.nix` into its module: authentik (3), immich (1), portainer (2), romm (3).
    - Declare `expressvpn_credentials` in both `workstation/vpn` and `services/arr.nix`.
    - Keep the GitHub keys in core or move them to workstation (open question 2).
    - Expect: alpha identical (same secret set). **Workstations change**: they lose the homelab secrets.

11. **Trim core.**
    - Move `vlc`, `qbittorrent`, `localsend` and `home-manager` from `core/base-tools.nix` into `workstation/system-apps.nix` (`localsend` could go in `workstation/localsend.nix`).
    - Make the `networkmanager`/`video` groups and `nh.flake` workstation-only.
    - Expect: **alpha changes**. Workstations may change because `systemPackages` order changes; confirm with nix-diff that the content is the same.

12. **Flake hygiene.**
    - `nix-build-check` (`flake.nix:224`): loop over `${toString (builtins.attrNames self.nixosConfigurations)}` so alpha is included.
    - Generate `deploy.nodes` from a `homelabHosts` attrset.
    - In the shellHook, write `.luarc.json` under `$(git rev-parse --show-toplevel)`.
    - Expect: all three identical. Run `nix flake check --no-build` as well.

13. **Docs.**
    - `README.md:13-29`: structure section, builder descriptions.
    - `docs/adding-a-host.md:79,116-145`: rewrite the module table from `ls modules/nixos/workstation modules/home`.
    - `docs/adding-a-homelab-node.md:3` (drop LXQt), `:16-24` (mention `services/`), `:135`, `:155-168` (deploy node is generated).
    - `docs/homelab.md:188`: `smb.nix` becomes `zach-nas.nix`.
    - `docs/secrets.md:132,152`.
    - Search for leftovers: `grep -rn 'optional/\|core/smb\|assets/\|themes.nix\|home/core' docs README.md modules hosts flake.nix`.

14. **(Refactor, not a move; before node #2)** Add the `homelab.publicHost` and `homelab.ingressIP` options (H4), and the `homelab.ingress` / `homelab.dashboard` registry (M7). Each is its own commit. alpha's drv should be identical once the defaults reproduce today's literals.

Dry-run all three hosts (`dry`) after steps 3, 5, 7, 9, 11 and 12. Only steps 4 and 11 change alpha's drv (step 14 should not), so `deploy .#alpha` is needed only after those. Every other step is a no-op for the server.

## Open questions for the owner

1. Do the workstations actually use `/mnt/zach_nas`, or is it only for xyOps on alpha? This decides which hosts import `optional/zach-nas.nix`.
2. Should alpha hold the GitHub SSH keys (`personal_`/`work_github_ssh_private_key`) and `tailscale_ssh_private_key`? `docs/adding-a-homelab-node.md:135` assumes yes.
3. Will node #2 run a different set of services from alpha (which makes M7 urgent, and raises whether authentik stays the single ingress), or replicate alpha?
4. Are you willing to give alpha its own age recipient and split `secrets.yaml` per role? That means re-encrypting, and `reimage` stops copying the workstation key.
5. Should homelab services stay "importing turns them on" with explicit imports, or move to `homelab.services.<x>.enable` plus auto-import?
6. Do you want large binaries (the 5.9 MB gif) co-located with their module, or kept in a top-level `assets/`? (The plan co-locates them.)
7. Should alpha keep `nh` (`core/default.nix:35` points at a repo path that probably does not exist there), or is deploy-rs the only path?
