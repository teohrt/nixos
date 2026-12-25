# Super+T quick-actions menu (walker dmenu). The menu is assembled from
# `desktop.toggleMenu.entries`: each feature adds its own entry next to the
# config that installs it (e.g. nixos/workstation/jellyfin.nix adds one via
# home-manager.sharedModules). Only generic desktop knobs with no other
# natural owner are defined here.
#
# Entry snippets run inside the toggle-menu bash script and may use:
#   menu PROMPT     — walker dmenu; reads options from stdin, prints choice
#   notify ARGS...  — notify-send
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.desktop.toggleMenu;

  entryType = lib.types.submodule (
    { name, ... }:
    {
      options = {
        label = lib.mkOption {
          type = lib.types.str;
          default = "printf '%s' ${lib.escapeShellArg name}";
          description = "Shell snippet whose stdout is the menu label (may vary with state, e.g. Start/Stop).";
        };
        run = lib.mkOption {
          type = lib.types.str;
          description = "Shell snippet run when the entry is picked; $1 is the label that was shown.";
        };
      };
    }
  );

  # Attr names become bash function names.
  fnName = name: "entry_" + lib.replaceStrings [ "-" ] [ "_" ] name;

  entryFns = lib.concatStrings (
    lib.mapAttrsToList (name: e: ''
      ${fnName name}_label() {
      ${e.label}
      }
      ${fnName name}_run() {
      ${e.run}
      }
    '') cfg.entries
  );

  toggle-menu = pkgs.writeShellScriptBin "toggle-menu" ''
    menu() { ${pkgs.walker}/bin/walker --dmenu -p "$1"; }
    notify() { ${pkgs.libnotify}/bin/notify-send "$@"; }

    ${entryFns}

    declare -A owner=()
    items=""
    for fn in ${lib.concatMapStringsSep " " fnName (lib.attrNames cfg.entries)}; do
      label=$("''${fn}_label")
      owner[$label]=$fn
      items+="$label"$'\n'
    done

    choice=$(printf '%s' "$items" | menu "Toggle")
    fn=''${owner[$choice]:-}
    [[ -n "$fn" ]] && "''${fn}_run" "$choice"
  '';
in
{
  options.desktop.toggleMenu.entries = lib.mkOption {
    type = lib.types.attrsOf entryType;
    default = { };
    description = "Entries of the Super+T toggle menu, keyed by a bash-identifier-safe name.";
  };

  config = {
    home.packages = [ toggle-menu ];

    desktop.toggleMenu.entries =
      let
        brightnessctl = "${pkgs.brightnessctl}/bin/brightnessctl";
        jq = "${pkgs.jq}/bin/jq";
        nmcli = "${pkgs.networkmanager}/bin/nmcli";
      in
      {
        brightness = {
          label = "echo Brightness";
          run = ''
            set_brightness() {
              ${brightnessctl} set "$1" -q
              notify -u low -t 1000 "Brightness" "$(${brightnessctl} -m | cut -d, -f4)"
            }
            current=$(${brightnessctl} -m | cut -d, -f4)
            case "$(printf "Minimum\n25%%\n50%%\n75%%\n100%%" | menu "Brightness ($current)")" in
              Minimum) set_brightness 1 ;;
              25%) set_brightness 25% ;;
              50%) set_brightness 50% ;;
              75%) set_brightness 75% ;;
              100%) set_brightness 100% ;;
            esac
          '';
        };

        volume = {
          label = "echo Volume";
          run = ''
            current=$(wpctl get-volume @DEFAULT_AUDIO_SINK@ | awk '{printf "%.0f%%", $2 * 100}')
            sub=$(printf "0%%\n25%%\n50%%\n75%%\n100%%" | menu "Volume ($current)")
            case "$sub" in
              0%|25%|50%|75%|100%) wpctl set-volume @DEFAULT_AUDIO_SINK@ "$sub" ;;
            esac
          '';
        };

        scale = {
          label = "echo Scale";
          run = ''
            current=$(hyprctl monitors -j | ${jq} -r '.[0].scale')
            sub=$(printf "2.0\n1.9\n1.8\n1.7\n1.6\n1.5\n1.4\n1.3\n1.2\n1.1\n1.0" | menu "Scale ($current)")
            [[ -z "$sub" ]] && return
            hyprctl eval "
              local monitors = hl.get_monitors()
              for _, m in ipairs(monitors) do
                hl.monitor({ output = m.name, mode = 'preferred', position = 'auto', scale = $sub })
              end
            "
            notify -u low -t 3000 "Scale" "$current → $sub"
          '';
        };

        webcam = {
          label = "echo 'Webcam Preview'";
          run = ''
            if pgrep -f "mpv.*title=webcam" > /dev/null; then
              pkill -f "mpv.*title=webcam"
              return
            fi
            cameras=""
            for dev in /dev/video*; do
              num=$(basename "$dev" | tr -dc '0-9')
              if [[ $((num % 2)) -eq 0 ]]; then
                name=$(cat "/sys/class/video4linux/$(basename $dev)/name" 2>/dev/null | sed 's/:$//')
                [[ -n "$name" ]] && cameras+="$name ($dev)\n"
              fi
            done

            choice=$(printf "$cameras" | menu "Camera")
            [[ -z "$choice" ]] && return

            device=$(echo "$choice" | grep -oP '/dev/video\d+')

            ${pkgs.mpv}/bin/mpv --no-osc --geometry=320x240-10-10 --ontop --no-border \
              --title=webcam --profile=low-latency --untimed --no-cache \
              av://v4l2:"$device" &
          '';
        };

        wifi-qr = {
          label = "echo 'WiFi QR'";
          run = ''
            local device
            device=$(ip route get 1.1.1.1 2>/dev/null | awk '{ for (i=1;i<=NF;i++) if ($i=="dev") { print $(i+1); exit } }')
            if [[ -z "$device" || ! -d "/sys/class/net/$device/wireless" ]]; then
              device=$(LC_ALL=C ${nmcli} -t -f DEVICE,TYPE,STATE device status 2>/dev/null |
                awk -F: '$2 == "wifi" && $3 ~ /^connected/ { print $1; exit }')
            fi
            if [[ -z "$device" ]]; then
              notify -u low "WiFi QR" "No active WiFi connection"
              return
            fi

            local uuid
            uuid=$(${nmcli} --get-values GENERAL.CON-UUID device show "$device" | head -n 1)
            if [[ -z "$uuid" || "$uuid" == "--" ]]; then
              notify -u low "WiFi QR" "No active WiFi connection"
              return
            fi

            mapfile -t fields < <(${nmcli} --show-secrets --escape no --get-values \
              802-11-wireless.ssid,802-11-wireless-security.key-mgmt,802-11-wireless-security.psk,802-11-wireless-security.wep-key0 \
              connection show uuid "$uuid")

            local ssid=''${fields[0]:-}
            local key_mgmt=''${fields[1]:-}
            local psk=''${fields[2]:-}
            local wep_key=''${fields[3]:-}

            if [[ -z "$ssid" ]]; then
              notify -u low "WiFi QR" "Could not read WiFi name"
              return
            fi

            local security password
            if [[ -n "$key_mgmt" && "$key_mgmt" != "none" ]]; then
              security=WPA; password=$psk
            elif [[ -n "$wep_key" ]]; then
              security=WEP; password=$wep_key
            else
              security=nopass; password=""
            fi

            local esc_ssid esc_pass
            esc_ssid=$(printf '%s' "$ssid" | sed 's/[\\;,:"]/\\&/g')
            esc_pass=$(printf '%s' "$password" | sed 's/[\\;,:"]/\\&/g')

            local payload="WIFI:T:$security;S:$esc_ssid;P:$esc_pass;;"
            local qr_file="/tmp/wifi-qr-$$.png"
            printf '%s' "$payload" | ${pkgs.qrencode}/bin/qrencode -t PNG -o "$qr_file" -s 10 -m 4

            ${pkgs.imv}/bin/imv -i wifi-qr "$qr_file" &
            local viewer_pid=$!
            sleep 0.3
            rm -f "$qr_file"
            wait "$viewer_pid" 2>/dev/null
          '';
        };
      };
  };
}
