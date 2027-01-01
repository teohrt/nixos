# Repo Structure

## Layout

```
.
├── flake.nix               # inputs, host builders, hosts, deploy nodes, checks, devShell
├── .sops.yaml + secrets/   # sops recipients and encrypted files (docs/secrets.md)
├── hosts/
│   ├── workstations/       # framework-16, my-thinkpad
│   └── homelab/            # alpha, beta
├── modules/
│   ├── nixos/
│   │   ├── core/           # every host
│   │   ├── workstation/    # desktop role
│   │   └── homelab/        # server role
│   │       ├── nas/        # beta's array and NFS shares
│   │       └── services/   # one module per service, imported per node
│   └── home/               # home-manager, workstations only
└── docs/
```

A directory with a `default.nix` is a bundle: importing the directory imports
everything it lists. `ls` a directory to see what's in it; the docs don't keep
a module list.

## Host builders

- **`mkHost hostPath { roleModules; extraModules; }`** is the base. It builds a
  `nixosSystem` from the host directory, `modules/nixos/core` and the sops-nix
  module, plus the role modules and any extra modules.
- **`mkWorkstationHost hostPath extraModules`** is `mkHost` plus home-manager
  (with `modules/home` for the user) and `modules/nixos/workstation`.
  nixos-hardware modules go in `extraModules`.
- **`mkHomelabHost hostPath extraModules`** is `mkHost` plus
  `modules/nixos/homelab`. It has no home-manager and no desktop.

Workstations are listed by hand in `nixosConfigurations`. Homelab nodes are
entries in the `homelabHosts` attrset, and each entry becomes
`nixosConfigurations.<name>` (from `hosts/homelab/<name>`) and
`deploy.nodes.<name>`, reached as `root@<name>` unless the entry sets
`hostname = "..."`.

Every host shares one base: Nix settings, the user, zsh, Docker, Tailscale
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
        hlmods(["core · homelab"])
        alpha("alpha<br/>+ services")
        beta("beta<br/>+ nas")
        hlmods --> alpha & beta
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
    class alpha,beta hlhost
    style WS fill:#5E81AC1A,stroke:#81A1C1,stroke-width:2px,color:#81A1C1
    style HL fill:#D087701A,stroke:#D08770,stroke-width:2px,color:#D08770
    linkStyle default stroke:#81A1C1,stroke-width:2px
```

## Dev shell

`nix develop`, or direnv (`.envrc` is `use flake`), gives you:

- **Pre-commit hooks**, from `checks.pre-commit-check`:
  - on commit: `nixfmt`, `statix`, `selene` (Lua, for the Hyprland config)
    and `lychee` (offline: dead relative links and `#anchors` in Markdown);
  - on push: `nix-build-check`, which dry-builds every host in
    `nixosConfigurations`, so new hosts are covered automatically.
- **`deploy .#<node>`** ([deploy-rs](https://github.com/serokell/deploy-rs)):
  builds locally, copies the closure as `root@<node>` over the tailnet,
  activates it, and rolls back if the SSH connection is lost after activation.
- **`reimage <host> <ip>`**: wipes and reinstalls a homelab node with
  nixos-anywhere. See [Adding a homelab node](adding-a-homelab-node.md).
- **`lua-language-server`**, plus a generated
  `modules/home/desktop/hyprland/.luarc.json` with Hyprland's Lua stubs.

```bash
nix flake check   # pre-commit hooks + deploy-rs schema checks
nix build .#nixosConfigurations.alpha.config.system.build.toplevel --dry-run
```
