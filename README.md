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
| **alpha** | 🏠 homelab | Application server |
| **beta** | 🏠 homelab | ZFS NAS server |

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

### Homelab

- **[Authentik](https://goauthentik.io)** SSO in front of nginx, tailnet-only
- **Media:** Jellyfin, Seerr, Sonarr, Radarr, Prowlarr, qBittorrent behind [Gluetun](https://github.com/qdm12/gluetun)
- **Photos & games:** Immich, RomM
- **Ops:** Homepage dashboard, Portainer, File Browser, xyOps
- [disko](https://github.com/nix-community/disko) + LUKS, installed with [nixos-anywhere](https://github.com/nix-community/nixos-anywhere)
- Every image pinned by digest
- **NAS (beta):** encrypted ZFS mirror, shared over NFS on the tailnet

</td>
</tr>
</table>

## Quick start

```bash
nix develop                                       # or let direnv do it (.envrc is `use flake`)
sudo nixos-rebuild switch --flake .#framework-16  # or `nh os switch` on a workstation
deploy .#alpha                                    # build locally, push to alpha, roll back on failure
```

## Docs

Each fact has one home; other pages link to it. Code beats docs: where a
page would only restate a `.nix` file, it names the file instead.

| | |
|---|---|
| 🗂️ [Repo structure](docs/repo.md) | Layout, host builders, dev shell and checks |
| 💻 [Adding a host](docs/adding-a-host.md) | New workstation: hardware config, flake entry, first build |
| 🏠 [Adding a homelab node](docs/adding-a-homelab-node.md) | `reimage`, first boot, after-reimage checklist |
| 🧰 [alpha first-run setup](docs/alpha-setup.md) | In-app setup of alpha's services on a fresh `/srv` |
| 🧭 [Homelab](docs/homelab.md) | How alpha works: architecture, exposure and trust, storage |
| 🗄️ [beta, the NAS](docs/beta.md) | Folders, sharing, alerts, and adding or replacing drives |
| 💾 [Backups](docs/backups.md) | What alpha backs up to beta, and how to restore it |
| 📜 [Decisions](docs/decisions.md) | Why things are the way they are |
| 🔐 [Secrets](docs/secrets.md) | sops files, keys, adding secrets and recipients |
| 🩺 [Troubleshooting](docs/troubleshooting.md) | Symptoms and fixes |
