{
  description = "NixOS configuration";

  inputs = {
    # Base
    nixpkgs.url = "github:nixos/nixpkgs/nixos-26.11";
    nixpkgs-unstable.url = "github:nixos/nixpkgs/nixos-unstable";
    home-manager = {
      url = "github:nix-community/home-manager/release-26.11";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    sops-nix.url = "github:Mic92/sops-nix";
    nixos-hardware.url = "github:NixOS/nixos-hardware/master";
    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Theming
    stylix = {
      url = "github:nix-community/stylix/release-26.11";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Workstation apps
    noctalia = {
      url = "github:noctalia-dev/noctalia";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    spicetify-nix = {
      url = "github:Gerg-L/spicetify-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    claude-desktop = {
      url = "github:GoByeBye/claude-desktop-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    herdr-nix = {
      url = "github:herdrdev/herdr-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    workmux.url = "github:raine/workmux";

    # Deployment
    deploy-rs = {
      url = "github:serokell/deploy-rs";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Dev tooling
    git-hooks = {
      url = "github:cachix/git-hooks.nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    inputs@{
      nixpkgs,
      nixpkgs-unstable,
      home-manager,
      sops-nix,
      nixos-hardware,
      spicetify-nix,
      claude-desktop,
      noctalia,
      herdr-nix,
      workmux,
      deploy-rs,
      git-hooks,
      ...
    }:
    let
      system = "x86_64-linux";
      username = "trace";

      pkgs = import nixpkgs {
        inherit system;
        config.allowUnfree = true;
      };
      pkgs-unstable = import nixpkgs-unstable {
        inherit system;
        config.allowUnfree = true;
      };

      # --- Host builders ---
      #
      # mkHost: base builder — core NixOS (docker, sops, tailscale) plus role modules
      # mkWorkstationHost: home-manager + modules/nixos/workstation (desktop, theming, GUI apps)
      # mkHomelabHost: modules/nixos/homelab (headless server, disko, root SSH for deploy-rs)

      mkHost =
        hostPath:
        {
          extraModules ? [ ],
          roleModules ? [ ],
        }:
        nixpkgs.lib.nixosSystem {
          specialArgs = { inherit inputs pkgs-unstable username; };
          modules = [
            hostPath
            { nixpkgs.hostPlatform = system; }
            ./modules/nixos/core
            sops-nix.nixosModules.sops
          ]
          ++ roleModules
          ++ extraModules;
        };

      mkWorkstationHost =
        hostPath: extraModules:
        mkHost hostPath {
          inherit extraModules;
          roleModules = [
            home-manager.nixosModules.home-manager
            {
              home-manager = {
                useGlobalPkgs = true;
                useUserPackages = true;
                backupFileExtension = "nixos-hm-backup";
                users.${username}.imports = [ ./modules/home ];
                extraSpecialArgs = {
                  inherit
                    pkgs-unstable
                    username
                    spicetify-nix
                    claude-desktop
                    noctalia
                    herdr-nix
                    ;
                };
              };
            }
            ./modules/nixos/workstation
          ];
        };

      mkHomelabHost =
        hostPath: extraModules:
        mkHost hostPath {
          inherit extraModules;
          roleModules = [ ./modules/nixos/homelab ];
        };

      # Homelab nodes: each gets a nixosConfiguration built from
      # hosts/homelab/<name> and a deploy-rs node reached over SSH at <name>.
      homelabHosts = {
        alpha = { };
        beta = { };
      };
    in
    {
      # --- Hosts ---

      nixosConfigurations = {
        # Workstations
        framework-16 = mkWorkstationHost ./hosts/workstations/framework-16 [
          nixos-hardware.nixosModules.framework-16-7040-amd
        ];
        my-thinkpad = mkWorkstationHost ./hosts/workstations/my-thinkpad [ ];
      }
      # Homelab
      // nixpkgs.lib.mapAttrs (
        name: cfg: mkHomelabHost (./hosts/homelab + "/${name}") (cfg.extraModules or [ ])
      ) homelabHosts;

      # --- Deployment ---

      deploy.nodes = nixpkgs.lib.mapAttrs (name: cfg: {
        hostname = cfg.hostname or name;
        sshUser = "root";
        profiles.system = {
          user = "root";
          path = deploy-rs.lib.${system}.activate.nixos inputs.self.nixosConfigurations.${name};
        };
      }) homelabHosts;

      # --- Dev tooling ---

      checks.${system} = (deploy-rs.lib.${system}.deployChecks inputs.self.deploy) // {
        pre-commit-check = git-hooks.lib.${system}.run {
          src = ./.;
          package = pkgs.prek;
          hooks = {
            nixfmt.enable = true;
            statix = {
              enable = true;
              # Written by nixos-generate-config on every reimage.
              settings.ignore = [ "hardware.nix" ];
            };
            selene.enable = true;
            # Dead relative links (docs → docs, docs → .nix files) and #anchors.
            # Offline: no network, so it stays fast and deterministic.
            lychee = {
              enable = true;
              types = [ "markdown" ];
              # lychee builds its HTTP client (and needs CA certs) even when
              # offline; the flake-check sandbox has none.
              entry = toString (
                pkgs.writeShellScript "lychee-offline" ''
                  export SSL_CERT_FILE=${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt
                  exec ${pkgs.lib.getExe pkgs.lychee} --offline --include-fragments --no-progress "$@"
                ''
              );
            };
            nix-build-check = {
              enable = true;
              name = "nix-build-check";
              stages = [ "pre-push" ];
              entry = toString (
                pkgs.writeShellScript "nix-build-check" ''
                  failed=0
                  for host in ${toString (builtins.attrNames inputs.self.nixosConfigurations)}; do
                    echo "Evaluating $host..."
                    if ! nix build .#nixosConfigurations.$host.config.system.build.toplevel --dry-run 2>&1; then
                      echo "FAIL: $host"
                      failed=1
                    fi
                  done
                  exit $failed
                ''
              );
              files = "\\.nix$";
              pass_filenames = false;
            };
            # Fails if the running Hyprland session reports deprecated config.
            # Checks the live config, so rebuild before pushing; skipped
            # outside a Hyprland session (e.g. over SSH).
            hyprland-deprecations = {
              enable = true;
              name = "hyprland-deprecations";
              stages = [ "pre-push" ];
              entry = toString (
                pkgs.writeShellScript "hyprland-deprecations" ''
                  [ -n "''${HYPRLAND_INSTANCE_SIGNATURE:-}" ] || { echo "no Hyprland session, skipping"; exit 0; }
                  [ "$(${pkgs.hyprland}/bin/hyprctl deprecated-config -j)" = "[]" ] || { ${pkgs.hyprland}/bin/hyprctl deprecated-config; exit 1; }
                ''
              );
              pass_filenames = false;
              always_run = true;
            };
          };
        };
      };

      devShells.${system}.default = pkgs.mkShell {
        buildInputs = inputs.self.checks.${system}.pre-commit-check.enabledPackages ++ [
          pkgs.lua-language-server
          pkgs.selene
          deploy-rs.packages.${system}.default
          # reimage <host> <ip>: wipe and reinstall a homelab node with
          # nixos-anywhere. Writes hosts/homelab/<host>/hardware.nix from the
          # target, so commit that afterwards. The node keeps its SSH host
          # key across reimages (<host>_ssh_host_ed25519_key in
          # secrets/homelab.yaml); a node without one gets a new key, stored
          # there, and the public half to pin is printed.
          (pkgs.writeShellScriptBin "reimage" ''
            set -euo pipefail
            umask 077
            HOST="''${1:?Usage: reimage <host> <ip>}"
            IP="''${2:?Usage: reimage <host> <ip>}"
            HOMELAB_KEY="$HOME/.config/sops/age/homelab.txt"
            [ -r "$HOMELAB_KEY" ] || { echo "missing $HOMELAB_KEY (homelab age key, in 1Password)" >&2; exit 1; }
            [ -d "hosts/homelab/$HOST" ] || { echo "run from the repo root; hosts/homelab/$HOST not found" >&2; exit 1; }

            read -srp "LUKS passphrase: " LUKS && echo
            read -srp "Account password (root + ${username}): " PASSWORD && echo
            EXTRA=$(mktemp -d)
            trap 'rm -rf "$EXTRA"; unset LUKS PASSWORD' EXIT

            # Read by users.users.*.hashedPasswordFile when the accounts are
            # created (mutableUsers is on, so not on later activations).
            install -d -m755 "$EXTRA/etc"
            ${pkgs.mkpasswd}/bin/mkpasswd -m sha-512 --stdin <<<"$PASSWORD" | tr -d '\n' > "$EXTRA/etc/initial-password-hash"
            chmod 600 "$EXTRA/etc/initial-password-hash"

            # The homelab age key (never a workstation key): decrypts only
            # secrets/common.yaml and secrets/homelab.yaml.
            install -d -m755 "$EXTRA/var/lib"
            install -d -m700 "$EXTRA/var/lib/sops-nix"
            install -m600 "$HOMELAB_KEY" "$EXTRA/var/lib/sops-nix/key.txt"

            # The node's SSH host key, so workstations' pins (and known_hosts)
            # stay valid. sshd only generates one if this file is missing.
            SECRETS=secrets/homelab.yaml
            HOSTKEY_NAME="''${HOST}_ssh_host_ed25519_key"
            HOSTKEY="$EXTRA/etc/ssh/ssh_host_ed25519_key"
            install -d -m755 "$EXTRA/etc/ssh"
            if ${pkgs.sops}/bin/sops -d --extract "[\"$HOSTKEY_NAME\"]" "$SECRETS" > "$HOSTKEY" 2>/dev/null; then
              chmod 600 "$HOSTKEY"
              NEW_HOSTKEY=
            else
              rm -f "$HOSTKEY"
              ${pkgs.openssh}/bin/ssh-keygen -q -t ed25519 -N "" -C "root@$HOST" -f "$HOSTKEY"
              ${pkgs.python3}/bin/python3 -c 'import json,sys; print(json.dumps(open(sys.argv[1]).read()))' "$HOSTKEY" \
                | ${pkgs.sops}/bin/sops set --value-stdin "$SECRETS" "[\"$HOSTKEY_NAME\"]"
              NEW_HOSTKEY=1
            fi
            ${pkgs.openssh}/bin/ssh-keygen -y -f "$HOSTKEY" > "$HOSTKEY.pub"
            chmod 644 "$HOSTKEY.pub"

            ${pkgs.nixos-anywhere}/bin/nixos-anywhere \
              --disk-encryption-keys /tmp/luks.key <(echo -n "$LUKS") \
              --extra-files "$EXTRA" \
              --generate-hardware-config nixos-generate-config "hosts/homelab/$HOST/hardware.nix" \
              --flake ".#$HOST" \
              "root@$IP"

            # The nixfmt check (and so deploy) rejects the generator's layout.
            ${pkgs.nixfmt}/bin/nixfmt "hosts/homelab/$HOST/hardware.nix"

            if [ -n "$NEW_HOSTKEY" ]; then
              echo
              echo "New SSH host key for $HOST, stored as $HOSTKEY_NAME in $SECRETS."
              echo "Pin it where workstations need it (e.g. programs.ssh.knownHosts):"
              echo "  $(cut -d' ' -f1,2 "$HOSTKEY.pub")"
            fi
          '')
        ];
        shellHook = ''
          ${inputs.self.checks.${system}.pre-commit-check.shellHook}

          cat > "$(git rev-parse --show-toplevel)/modules/home/desktop/hyprland/.luarc.json" <<'LUARC'
          {
            "runtime": { "version": "Lua 5.4" },
            "workspace": {
              "library": ["${pkgs.hyprland}/share/hypr/stubs"],
              "checkThirdParty": false
            },
            "diagnostics": {
              "globals": ["hl"]
            }
          }
          LUARC
        '';
      };
    };
}
