<div align="center">

# nixos

</div>

> [!WARNING]
> This is my personal configuration, shared as an example. It's tailored to my
> hardware, workflow and preferences, so copying it wholesale is unlikely to
> work without real adaptation.

## The machines

| Host | Role | Hardware |
|------|------|----------|
| **framework-16** | 💻 workstation | Framework 16 |
| **my-thinkpad** | 💻 workstation | ThinkPad T480s |
| **alpha** | 🏠 homelab | Headless server |

Every machine shares one base: Nix settings, the user, zsh, Docker, Tailscale
and [sops-nix](https://github.com/Mic92/sops-nix) secrets.

```mermaid
%%{init: {"flowchart": {"curve": "basis", "nodeSpacing": 24, "rankSpacing": 40, "padding": 12}}}%%
flowchart TD
    flake(["❄️ flake.nix"])

    subgraph WS["💻 mkWorkstationHost"]
        direction TB
        wsmods(["core · workstation<br/>+ home-manager"])
        fw("framework-16")
        tp("my-thinkpad")
        wsmods --> fw & tp
    end

    subgraph HL["🏠 mkHomelabHost"]
        direction TB
        hlmods(["core · homelab<br/>+ services"])
        alpha("alpha")
        hlmods --> alpha
    end

    flake --> WS
    flake --> HL

    classDef flake fill:#5E81AC,stroke:#ECEFF4,stroke-width:2px,color:#ECEFF4,font-weight:bold
    classDef mods fill:#88C0D0,stroke:#5E81AC,color:#2E3440
    classDef wshost fill:#A3BE8C,stroke:#4C566A,color:#2E3440
    classDef hlhost fill:#EBCB8B,stroke:#4C566A,color:#2E3440
    class flake flake
    class wsmods,hlmods mods
    class fw,tp wshost
    class alpha hlhost
    style WS fill:#5E81AC1A,stroke:#81A1C1,stroke-width:2px,color:#81A1C1
    style HL fill:#D087701A,stroke:#D08770,stroke-width:2px,color:#D08770
    linkStyle default stroke:#81A1C1,stroke-width:2px
```

## What's inside

<table>
<tr>
<td valign="top" width="50%">

### Desktop

- **[Hyprland](https://hyprland.org)**, configured in Lua
- **[Noctalia](https://noctalia.dev/)** shell, with a custom privacy plugin
- **[Walker](https://github.com/abenz1267/walker)** launcher, **hypridle** with an ASCII screensaver
- **[Stylix](https://nix-community.github.io/stylix/)**: Nord everywhere, JetBrains Mono Nerd Font
- kitty, Firefox, VS Code, Obsidian, Slack, Spotify ([spicetify](https://github.com/Gerg-L/spicetify-nix)), Claude Desktop
- Steam, Wine, KVM, ExpressVPN over OpenVPN

</td>
<td valign="top" width="50%">

### Homelab (alpha)

- **[Authentik](https://goauthentik.io)** SSO in front of nginx, tailnet-only
- **Media:** Jellyfin, Seerr, Sonarr, Radarr, Prowlarr, qBittorrent behind [Gluetun](https://github.com/qdm12/gluetun)
- **Photos & games:** Immich, RomM
- **Ops:** Homepage dashboard, Portainer, File Browser, xyOps
- [disko](https://github.com/nix-community/disko) + LUKS, installed with [nixos-anywhere](https://github.com/nix-community/nixos-anywhere)
- Every image pinned by digest

</td>
</tr>
</table>

## Quick start

```bash
nix develop                                       # or let direnv do it (.envrc is `use flake`)
sudo nixos-rebuild switch --flake .#framework-16  # or `nh os switch` on a workstation
deploy .#alpha                                    # build locally, push to alpha, roll back on failure
```

<details>
<summary><b>What the dev shell gives you</b></summary>

- **Pre-commit hooks**, from `checks.pre-commit-check`:
  - on commit: `nixfmt`, `statix` and `selene` (Lua, for the Hyprland config);
  - on push: `nix-build-check`, which dry-builds every host in
    `nixosConfigurations`, so new hosts are covered automatically.
- **`deploy`** ([deploy-rs](https://github.com/serokell/deploy-rs)): builds
  locally, copies over SSH, activates, and rolls back if the connection drops.
- **`reimage <host> <ip>`**: wipes and reinstalls a homelab node with
  nixos-anywhere. See [Adding a homelab node](docs/adding-a-homelab-node.md).
- **`lua-language-server`**, plus a generated
  `modules/home/desktop/hyprland/.luarc.json` with Hyprland's Lua stubs.

```bash
nix flake check   # pre-commit hooks + deploy-rs schema checks
nix build .#nixosConfigurations.alpha.config.system.build.toplevel --dry-run
```

</details>

## Layout

```
.
├── flake.nix               # inputs, host builders, hosts, deploy nodes, checks, devShell
├── .sops.yaml              # sops recipients per secrets file
├── secrets/
│   ├── common.yaml         # every host
│   ├── workstation.yaml    # workstations only
│   └── homelab.yaml        # homelab nodes
├── hosts/
│   ├── workstations/
│   │   ├── framework-16/
│   │   └── my-thinkpad/
│   └── homelab/
│       └── alpha/
├── modules/
│   ├── nixos/
│   │   ├── core/           # every host: nix, boot, user, shell, docker, sops, tailscale
│   │   ├── workstation/    # desktop, theming, GUI apps, VPN, secrets, alpha mount
│   │   ├── homelab/        # disko, root SSH for deploy-rs, homelab options
│   │   │   └── services/   # one module per service, imported per node
│   │   └── optional/       # opt-in for any role
│   └── home/               # home-manager, workstations only
│       ├── apps/
│       └── desktop/
└── docs/
```

A directory with a `default.nix` is a bundle: importing the directory imports
everything it lists. `ls` a directory to see what's in it. The docs don't
maintain a list of every module.

<details>
<summary><b>How the host builders work</b></summary>

- **`mkHost hostPath { roleModules; extraModules; }`** is the base. It builds a
  `nixosSystem` from the host directory, `modules/nixos/core` and the sops-nix
  module, plus the role modules and any extra modules.
- **`mkWorkstationHost hostPath extraModules`** is `mkHost` plus home-manager
  (with `modules/home` for the user) and `modules/nixos/workstation`.
  nixos-hardware modules go in `extraModules`.
- **`mkHomelabHost hostPath extraModules`** is `mkHost` plus
  `modules/nixos/homelab`. It has no home-manager and no desktop.

Workstations are listed by hand in `nixosConfigurations`. Homelab nodes are
entries in the `homelabHosts` attrset, and each entry becomes two things:
- `nixosConfigurations.<name>`, built from `hosts/homelab/<name>`;
- `deploy.nodes.<name>`, which deploy-rs reaches as `root@<name>`. To use a
  different address, set `hostname = "..."` in the entry.

</details>

## Secrets

Secrets are encrypted with [sops](https://github.com/getsops/sops) and age, and
split by role:
- workstations can decrypt every file;
- homelab nodes have their own key, which opens `common.yaml` and
  `homelab.yaml` only.

Each secret is declared in the module that uses it. See
[Secrets management](docs/secrets.md).

## Docs

| | |
|---|---|
| 💻 [Adding a host](docs/adding-a-host.md) | New workstation: hardware config, role bundle, secrets |
| 🏠 [Adding a homelab node](docs/adding-a-homelab-node.md) | `reimage`, first boot, in-app setup, after-reimage checklist |
| 🧭 [Homelab](docs/homelab.md) | alpha's services, exposure model, storage and mounts |
| 🔐 [Secrets management](docs/secrets.md) | Files, recipients, adding secrets and keys |
| 📝 `docs/reviews/` | Dated reviews of the repo; they describe it as it was at the time |
