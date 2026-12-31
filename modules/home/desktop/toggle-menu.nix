# Super+T quick-actions menu (walker dmenu). The menu is assembled from
# `desktop.toggleMenu.entries`: each feature adds its own entry next to the
# config that installs it (e.g. nixos/workstation/jellyfin.nix adds one via
# home-manager.sharedModules). Only generic desktop knobs with no other
# natural owner are defined here.
#
# Each entry's action is its own program (usually writeShellApplication), so
# it runs in its own process, declares its own runtimeInputs, is shellchecked
# at build time, and can be run by hand from its store path for debugging.
# Actions take no arguments: if they depend on state (start vs stop), they
# check it themselves rather than parsing the label. Exit 0 on cancel; a
# non-zero exit makes the menu raise a "failed" notification. stderr lands
# in the journal: journalctl --user -t toggle-menu
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.desktop.toggleMenu;

  entryType = lib.types.submodule {
    options = {
      label = lib.mkOption {
        type = lib.types.either lib.types.str lib.types.package;
        description = "Menu label: a fixed string, or a program whose stdout is the label (for state-dependent labels like Start/Stop).";
      };
      run = lib.mkOption {
        type = lib.types.package;
        description = "Program run (via lib.getExe, no arguments) when the entry is picked.";
      };
    };
  };

  labelArg =
    e: if lib.isString e.label then lib.escapeShellArg e.label else ''"$(${lib.getExe e.label})"'';

  toggle-menu = pkgs.writeShellApplication {
    name = "toggle-menu";
    runtimeInputs = [
      pkgs.walker
      pkgs.systemd
      pkgs.libnotify
    ];
    text = ''
      # Launched from Hyprland, stderr goes nowhere useful: send it (ours,
      # the label programs', and the action's) to the journal instead.
      # Read with: journalctl --user -t toggle-menu
      if [[ ! -t 2 ]]; then
        exec 2> >(systemd-cat -t toggle-menu -p warning)
      fi

      declare -A actions=()
      items=""
      add() {
        [[ -n "$1" ]] || return 0
        actions[$1]=$2
        items+="$1"$'\n'
      }

      ${lib.concatMapStrings (e: "add ${labelArg e} ${lib.getExe e.run}\n") (lib.attrValues cfg.entries)}
      choice=$(printf '%s' "$items" | walker --dmenu -p "Toggle") || exit 0
      action=''${actions[$choice]:-}
      [[ -n "$action" ]] || exit 0

      # Actions exit 0 on cancel; non-zero means something actually broke.
      status=0
      "$action" || status=$?
      if ((status != 0)); then
        echo "$choice: $action exited $status" >&2
        notify-send -u critical "Toggle menu" "$choice failed (exit $status)\njournalctl --user -t toggle-menu"
      fi
      exit "$status"
    '';
  };

  staticLabels = lib.filter lib.isString (lib.mapAttrsToList (_: e: e.label) cfg.entries);
in
{
  options.desktop.toggleMenu.entries = lib.mkOption {
    type = lib.types.attrsOf entryType;
    default = { };
    description = "Entries of the Super+T toggle menu.";
  };

  config = {
    assertions = [
      {
        assertion = lib.length staticLabels == lib.length (lib.unique staticLabels);
        message = "desktop.toggleMenu.entries: duplicate labels";
      }
    ];

    home.packages = [ toggle-menu ];

    desktop.toggleMenu.entries = {
      brightness = {
        label = "Brightness";
        run = pkgs.writeShellApplication {
          name = "toggle-menu-brightness";
          runtimeInputs = [
            pkgs.brightnessctl
            pkgs.walker
            pkgs.libnotify
          ];
          text = ''
            current=$(brightnessctl -m | cut -d, -f4)
            sub=$(printf 'Minimum\n25%%\n50%%\n75%%\n100%%\n' | walker --dmenu -p "Brightness ($current)") || exit 0
            case "$sub" in
              Minimum) value=1 ;;
              25% | 50% | 75% | 100%) value=$sub ;;
              *) exit 0 ;;
            esac
            brightnessctl set "$value" -q
            notify-send -u low -t 1000 "Brightness" "$(brightnessctl -m | cut -d, -f4)"
          '';
        };
      };

      volume = {
        label = "Volume";
        run = pkgs.writeShellApplication {
          name = "toggle-menu-volume";
          runtimeInputs = [
            pkgs.wireplumber
            pkgs.walker
            pkgs.gawk
          ];
          text = ''
            current=$(wpctl get-volume @DEFAULT_AUDIO_SINK@ | awk '{printf "%.0f%%", $2 * 100}')
            sub=$(printf '0%%\n25%%\n50%%\n75%%\n100%%\n' | walker --dmenu -p "Volume ($current)") || exit 0
            case "$sub" in
              0% | 25% | 50% | 75% | 100%) wpctl set-volume @DEFAULT_AUDIO_SINK@ "$sub" ;;
            esac
          '';
        };
      };

      scale = {
        label = "Scale";
        run = pkgs.writeShellApplication {
          name = "toggle-menu-scale";
          # hyprctl comes from PATH so it always matches the running Hyprland.
          runtimeInputs = [
            pkgs.jq
            pkgs.walker
            pkgs.libnotify
          ];
          text = ''
            current=$(hyprctl monitors -j | jq -r '.[0].scale')
            sub=$(printf '2.0\n1.9\n1.8\n1.7\n1.6\n1.5\n1.4\n1.3\n1.2\n1.1\n1.0\n' | walker --dmenu -p "Scale ($current)") || exit 0
            [[ "$sub" =~ ^[0-9]+(\.[0-9]+)?$ ]] || exit 0
            hyprctl eval "
              local monitors = hl.get_monitors()
              for _, m in ipairs(monitors) do
                hl.monitor({ output = m.name, mode = 'preferred', position = 'auto', scale = $sub })
              end
            "
            notify-send -u low -t 3000 "Scale" "$current → $sub"
          '';
        };
      };

      webcam = {
        label = "Webcam Preview";
        run = pkgs.writeShellApplication {
          name = "toggle-menu-webcam";
          runtimeInputs = [
            pkgs.procps
            pkgs.mpv
            pkgs.walker
          ];
          text = ''
            if pgrep -f "mpv.*title=webcam" >/dev/null; then
              pkill -f "mpv.*title=webcam"
              exit 0
            fi

            # Even-numbered /dev/videoN nodes are the capture devices.
            cameras=""
            for dev in /dev/video*; do
              [[ -e "$dev" ]] || continue
              node=$(basename "$dev")
              num=''${node//[!0-9]/}
              if ((num % 2 == 0)); then
                name=$(sed 's/:$//' "/sys/class/video4linux/$node/name" 2>/dev/null || true)
                if [[ -n "$name" ]]; then
                  cameras+="$name ($dev)"$'\n'
                fi
              fi
            done

            choice=$(printf '%s' "$cameras" | walker --dmenu -p "Camera") || exit 0
            device=$(grep -oP '/dev/video\d+' <<<"$choice") || exit 0

            mpv --no-osc --geometry=320x240-10-10 --ontop --no-border \
              --title=webcam --profile=low-latency --untimed --no-cache \
              av://v4l2:"$device" &
          '';
        };
      };

      wifi-qr = {
        label = "WiFi QR";
        run = pkgs.writeShellApplication {
          name = "toggle-menu-wifi-qr";
          runtimeInputs = [
            pkgs.iproute2
            pkgs.networkmanager
            pkgs.qrencode
            pkgs.imv
            pkgs.libnotify
            pkgs.gawk
          ];
          text = ''
            fail() {
              notify-send -u low "WiFi QR" "$1"
              exit 0
            }

            device=$(ip route get 1.1.1.1 2>/dev/null | awk '{ for (i=1;i<=NF;i++) if ($i=="dev") { print $(i+1); exit } }' || true)
            if [[ -z "$device" || ! -d "/sys/class/net/$device/wireless" ]]; then
              device=$(LC_ALL=C nmcli -t -f DEVICE,TYPE,STATE device status 2>/dev/null |
                awk -F: '$2 == "wifi" && $3 ~ /^connected/ { print $1; exit }' || true)
            fi
            [[ -n "$device" ]] || fail "No active WiFi connection"

            uuid=$(nmcli --get-values GENERAL.CON-UUID device show "$device" | head -n 1 || true)
            [[ -n "$uuid" && "$uuid" != "--" ]] || fail "No active WiFi connection"

            mapfile -t fields < <(nmcli --show-secrets --escape no --get-values \
              802-11-wireless.ssid,802-11-wireless-security.key-mgmt,802-11-wireless-security.psk,802-11-wireless-security.wep-key0 \
              connection show uuid "$uuid")

            ssid=''${fields[0]:-}
            key_mgmt=''${fields[1]:-}
            psk=''${fields[2]:-}
            wep_key=''${fields[3]:-}
            [[ -n "$ssid" ]] || fail "Could not read WiFi name"

            if [[ -n "$key_mgmt" && "$key_mgmt" != "none" ]]; then
              security=WPA password=$psk
            elif [[ -n "$wep_key" ]]; then
              security=WEP password=$wep_key
            else
              security=nopass password=""
            fi

            esc_ssid=$(printf '%s' "$ssid" | sed 's/[\\;,:"]/\\&/g')
            esc_pass=$(printf '%s' "$password" | sed 's/[\\;,:"]/\\&/g')

            qr_file=$(mktemp --suffix=.png)
            printf '%s' "WIFI:T:$security;S:$esc_ssid;P:$esc_pass;;" | qrencode -t PNG -o "$qr_file" -s 10 -m 4

            imv -i wifi-qr "$qr_file" &
            viewer_pid=$!
            sleep 0.3
            rm -f "$qr_file"
            wait "$viewer_pid" 2>/dev/null || true
          '';
        };
      };
    };
  };
}
