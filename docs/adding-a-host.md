# Adding a New Machine

This covers workstations. Homelab nodes are installed remotely with `reimage`;
follow [Adding a homelab node](adding-a-homelab-node.md) instead.

## What a host gets

The host builders in `flake.nix` add the shared modules, so a host's
`default.nix` holds only what's specific to that machine.

| Builder | Bundles |
|---------|---------|
| every host (`mkHost`) | `modules/nixos/core`: nix settings, systemd-boot, the `trace` user and zsh, base CLI tools, Docker (socket-activated), sops-nix with `secrets/common.yaml`, Tailscale and tailnet-only SSH |
| `mkWorkstationHost` | the above, plus `modules/nixos/workstation` (Hyprland and greetd, PipeWire, Bluetooth, printing, Stylix theme, NetworkManager, network privacy, GUI apps, Steam, Wine, libvirt, LocalSend, ExpressVPN, workstation secrets, the SSHFS mount of alpha) and home-manager with `modules/home` (Hyprland config, Noctalia shell, Walker, hypridle, terminal, browsers, editors, SSH config) |
| `mkHomelabHost` | core plus `modules/nixos/homelab`; see the node guide |

Each bundle's `default.nix` lists what it imports. To see what's actually in
them, look rather than trusting a list here:

```bash
ls modules/nixos/core modules/nixos/workstation modules/home modules/home/*/
```

Modules that any role can opt into live in `modules/nixos/optional/` and are
imported by the host (today: `zach-nas.nix`, the `/mnt/zach_nas` SMB mount).

## 1. Install NixOS and generate the hardware config

Install NixOS on the machine with the normal installer, then:

```bash
nixos-generate-config --show-hardware-config > hardware.nix
```

## 2. Create the host directory

```
hosts/workstations/<hostname>/
  default.nix
  hardware.nix     # from step 1
```

`default.nix`, modelled on `hosts/workstations/my-thinkpad/default.nix`:

```nix
{ pkgs, ... }:
{
  imports = [
    ./hardware.nix
    # ../../../modules/nixos/optional/zach-nas.nix   # if it needs /mnt/zach_nas
  ];

  networking.hostName = "<hostname>";

  # Hardware-specific config goes here (audio fixes, GPU drivers, etc.)

  system.stateVersion = "26.05"; # the release at install time; never change it
}
```

For hardware quirks, see the existing hosts: `framework-16` has WirePlumber
rules forcing the speaker profile, Bluetooth audio auto-switching and a GTK
renderer override; `my-thinkpad` has an Intel media driver and a Wi-Fi 6
workaround.

## 3. Check for a nixos-hardware module

The flake includes [nixos-hardware](https://github.com/NixOS/nixos-hardware)
for vendor-specific fixes. Browse the repo, or list its modules:

```bash
nix flake show github:NixOS/nixos-hardware
```

Examples: `framework-16-7040-amd`, `framework-13-7040-amd`,
`lenovo-thinkpad-t480`.

## 4. Register the host in `flake.nix`

Add it to `nixosConfigurations`:

```nix
my-new-machine = mkWorkstationHost ./hosts/workstations/my-new-machine [
  # nixos-hardware.nixosModules.<module>   # if there is one
];
```

The pre-push hook dry-builds every `nixosConfigurations` entry, so the new
host is checked from then on.

## 5. Secrets

Generate an age key on the new machine, add it to `.sops.yaml` and run `sops
updatekeys` from a workstation that can already decrypt. See
[Adding a recipient](secrets.md#adding-a-recipient). Until that's done, the
first rebuild will fail to decrypt.

If the new host should be reachable as an SSH alias from the others, add it to
`modules/home/ssh.nix` (only `thinkpad`, `framework` and `alpha` are defined;
there's no catch-all for tailnet hosts).

## 6. Build it

On the new machine, with the repo cloned to `~/Dev/other/nixos` (where
`programs.nh.flake` points):

```bash
sudo nixos-rebuild switch --flake .#<hostname>
# later: nh os switch
```
