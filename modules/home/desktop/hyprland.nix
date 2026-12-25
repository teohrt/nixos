# Hyprland window manager configuration: thin Nix shim that generates context.lua
# with Stylix colors and Nix store paths, symlinks Lua config files, and packages
# helper shell scripts (screenshot, toggle-menu, voice-input).
{
  pkgs,
  config,
  ...
}:
let
  # Lua data file generated at Nix build time.
  # Provides Stylix colors, Nix store binary paths, opacity settings, and
  # default scale to the hand-written Lua config files.
  contextLua = pkgs.writeText "context.lua" ''
    local M = {}

    -- Hostname (read at Lua runtime)
    do
      local f = io.open("/etc/hostname", "r")
      if f then
        M.hostname = f:read("*l"):match("^%s*(.-)%s*$")
        f:close()
      else
        M.hostname = "unknown"
      end
    end

    local scales = { ["framework-16"] = 1.25 }
    M.default_scale = scales[M.hostname] or 1

    -- Stylix base16 colors
    M.colors = {
      base00 = "#${config.lib.stylix.colors.base00}",
      base01 = "#${config.lib.stylix.colors.base01}",
      base02 = "#${config.lib.stylix.colors.base02}",
      base03 = "#${config.lib.stylix.colors.base03}",
      base04 = "#${config.lib.stylix.colors.base04}",
      base05 = "#${config.lib.stylix.colors.base05}",
      base06 = "#${config.lib.stylix.colors.base06}",
      base07 = "#${config.lib.stylix.colors.base07}",
      base08 = "#${config.lib.stylix.colors.base08}",
      base09 = "#${config.lib.stylix.colors.base09}",
      base0A = "#${config.lib.stylix.colors.base0A}",
      base0B = "#${config.lib.stylix.colors.base0B}",
      base0C = "#${config.lib.stylix.colors.base0C}",
      base0D = "#${config.lib.stylix.colors.base0D}",
      base0E = "#${config.lib.stylix.colors.base0E}",
      base0F = "#${config.lib.stylix.colors.base0F}",
    }

    -- Stylix opacity settings
    M.opacity = {
      applications = ${toString config.stylix.opacity.applications},
      terminal = ${toString config.stylix.opacity.terminal},
    }

    M.plugins = {
      dynamic_cursors = "${pkgs.hyprlandPlugins.hypr-dynamic-cursors}/lib/libhypr-dynamic-cursors.so",

    }

    return M
  '';

  # --- Shell scripts (writeShellScriptBin so they install as named commands) ---

  walker = "${pkgs.walker}/bin/walker";
  nmcli = "${pkgs.networkmanager}/bin/nmcli";
  qrencode = "${pkgs.qrencode}/bin/qrencode";
  imv = "${pkgs.imv}/bin/imv";

  # Countdown reminders backed by systemd transient timers
  remind = pkgs.writeShellScriptBin "remind" ''
    notify="${pkgs.libnotify}/bin/notify-send"
    reminder_dir="''${XDG_RUNTIME_DIR:-/tmp}/reminders"
    dbus_addr="''${DBUS_SESSION_BUS_ADDRESS:-unix:path=/run/user/$(id -u)/bus}"

    case "''${1:-}" in
      show)
        body=""
        while IFS= read -r timer; do
          unit="''${timer%.timer}"; name="''${unit#remind-}"
          mins="''${name%%m-*}"; set_at="''${name##*m-}"
          msg=""; [[ -f "$reminder_dir/$unit.message" ]] && msg=$(<"$reminder_dir/$unit.message")
          body+="''${msg:-''${mins}-min reminder} at $(date -d "@$(( set_at + mins * 60 ))" "+%-I:%M %p")"$'\n'
        done < <(systemctl --user list-timers --all --no-legend --no-pager "remind-*.timer" 2>/dev/null | awk 'NF > 1 { print $(NF-1) }')
        [[ -z "$body" ]] \
          && "$notify" -u low "Reminders" "No active reminders" \
          || "$notify" -u low "Reminders" "''${body%$'\n'}"
        ;;
      clear)
        systemctl --user list-timers --all --no-legend --no-pager "remind-*.timer" 2>/dev/null \
          | awk 'NF > 1 { print $(NF-1) }' | xargs -r systemctl --user stop 2>/dev/null || true
        rm -f "$reminder_dir"/remind-*.message 2>/dev/null || true
        "$notify" -u low "Reminders" "Cleared"
        ;;
      "")
        echo "Usage: remind [minutes] [message] | show | clear" >&2
        exit 1
        ;;
      *)
        [[ "$1" =~ ^[0-9]+$ ]] || { echo "Error: minutes must be a number" >&2; exit 1; }
        minutes=$1 msg="''${2:-}"
        unit="remind-''${minutes}m-$(date +%s)"
        remind_at=$(date -d "+$minutes minutes" "+%-I:%M %p")
        mkdir -p "$reminder_dir"
        [[ -n "$msg" ]] && printf '%s' "$msg" > "$reminder_dir/$unit.message"
        systemd-run --user --quiet --collect \
          --setenv=DBUS_SESSION_BUS_ADDRESS="$dbus_addr" \
          --on-active="''${minutes}m" --unit="$unit" \
          ${pkgs.bash}/bin/bash -c '${pkgs.libnotify}/bin/notify-send -u normal "Reminder" "$1"; rm -f "$2"' \
          bash "''${msg:-''${minutes}-minute reminder}" "$reminder_dir/$unit.message"
        "$notify" -u low "''${msg:-Reminder} in $minutes minutes" "Set for $remind_at"
        ;;
    esac
  '';

  # Toggle menu - quick actions via walker dmenu
  toggle-menu = pkgs.writeShellScriptBin "toggle-menu" ''
    set_brightness() {
      ${pkgs.brightnessctl}/bin/brightnessctl set "$1" -q
      current=$(${pkgs.brightnessctl}/bin/brightnessctl -m | cut -d, -f4)
      ${pkgs.libnotify}/bin/notify-send -u low -t 1000 "Brightness" "$current"
    }

    toggle_webcam() {
      if pgrep -f "mpv.*title=webcam" > /dev/null; then
        pkill -f "mpv.*title=webcam"
      else
        cameras=""
        for dev in /dev/video*; do
          num=$(basename "$dev" | tr -dc '0-9')
          if [[ $((num % 2)) -eq 0 ]]; then
            name=$(cat "/sys/class/video4linux/$(basename $dev)/name" 2>/dev/null | sed 's/:$//')
            [[ -n "$name" ]] && cameras+="$name ($dev)\n"
          fi
        done

        choice=$(printf "$cameras" | ${walker} --dmenu -p "Camera")
        [[ -z "$choice" ]] && return

        device=$(echo "$choice" | grep -oP '/dev/video\d+')

        ${pkgs.mpv}/bin/mpv --no-osc --geometry=320x240-10-10 --ontop --no-border \
          --title=webcam --profile=low-latency --untimed --no-cache \
          av://v4l2:"$device" &
      fi
    }

    show_wifi_qr() {
      local device
      device=$(ip route get 1.1.1.1 2>/dev/null | awk '{ for (i=1;i<=NF;i++) if ($i=="dev") { print $(i+1); exit } }')
      if [[ -z "$device" || ! -d "/sys/class/net/$device/wireless" ]]; then
        device=$(LC_ALL=C ${nmcli} -t -f DEVICE,TYPE,STATE device status 2>/dev/null |
          awk -F: '$2 == "wifi" && $3 ~ /^connected/ { print $1; exit }')
      fi
      if [[ -z "$device" ]]; then
        ${pkgs.libnotify}/bin/notify-send -u low "WiFi QR" "No active WiFi connection"
        return
      fi

      local uuid
      uuid=$(${nmcli} --get-values GENERAL.CON-UUID device show "$device" | head -n 1)
      if [[ -z "$uuid" || "$uuid" == "--" ]]; then
        ${pkgs.libnotify}/bin/notify-send -u low "WiFi QR" "No active WiFi connection"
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
        ${pkgs.libnotify}/bin/notify-send -u low "WiFi QR" "Could not read WiFi name"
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
      printf '%s' "$payload" | ${qrencode} -t PNG -o "$qr_file" -s 10 -m 4

      ${imv} -i wifi-qr "$qr_file" &
      local viewer_pid=$!
      sleep 0.3
      rm -f "$qr_file"
      wait "$viewer_pid" 2>/dev/null
    }

    if [ -f /run/spoof-enabled ]; then
      spoof_option="Disable Spoof"
    else
      spoof_option="Enable Spoof"
    fi

    if systemctl is-active --quiet jellyfin; then
      jellyfin_option="Stop Jellyfin"
    else
      jellyfin_option="Start Jellyfin"
    fi

    toggle_jellyfin() {
      local notify="${pkgs.libnotify}/bin/notify-send"
      if [[ "$1" == "Stop Jellyfin" ]]; then
        if systemctl stop jellyfin; then
          $notify -u low "Jellyfin" "Stopped"
        else
          $notify -u critical "Jellyfin" "Failed to stop — see journalctl -u jellyfin"
        fi
        return
      fi
      if ! systemctl start jellyfin; then
        $notify -u critical "Jellyfin" "Failed to start — see journalctl -u jellyfin"
        return
      fi
      local lan_ip
      lan_ip=$(ip route get 1.1.1.1 2>/dev/null | awk '{ for (i=1;i<=NF;i++) if ($i=="src") { print $(i+1); exit } }')
      $notify "Jellyfin started" "Tailnet: http://$(hostname):8096\nLAN: http://''${lan_ip:-unknown}:8096"
    }

    set_scale() {
      prev=$(hyprctl monitors -j | ${pkgs.jq}/bin/jq -r '.[0].scale')
      hyprctl eval "
        local monitors = hl.get_monitors()
        for _, m in ipairs(monitors) do
          hl.monitor({ output = m.name, mode = 'preferred', position = 'auto', scale = $1 })
        end
      "
      ${pkgs.libnotify}/bin/notify-send -u low -t 3000 "Scale" "$prev → $1"
    }

    choice=$(printf "WiFi QR\nReminder\nWebcam Preview\nScreensaver\nBrightness\nVolume\nScale\n$jellyfin_option\n$spoof_option" | ${walker} --dmenu -p "Toggle")
    case "$choice" in
      "WiFi QR")
        show_wifi_qr
        ;;
      "Reminder")
        sub=$(printf "Show\nClear" | ${walker} --dmenu -p "Remind in (min)")
        case "$sub" in
          "Show")  remind show ;;
          "Clear") remind clear ;;
          *)
            mins=$(printf '%s' "$sub" | grep -oE '^[0-9]+')
            if [[ -n "$mins" ]]; then
              msg=$(printf "(no message)\n" | ${walker} --dmenu -p "Reminder message (optional)")
              [[ "$msg" == "(no message)" || -z "$msg" ]] && msg=""
              remind "$mins" "$msg"
            fi
            ;;
        esac
        ;;
      "Webcam Preview")
        toggle_webcam
        ;;
      "Screensaver")
        launch-screensaver
        ;;
      "Brightness")
        current=$(${pkgs.brightnessctl}/bin/brightnessctl -m | cut -d, -f4)
        sub=$(printf "Minimum\n25%%\n50%%\n75%%\n100%%" | ${walker} --dmenu -p "Brightness ($current)")
        case "$sub" in
          Minimum) set_brightness 1 ;;
          25%) set_brightness 25% ;;
          50%) set_brightness 50% ;;
          75%) set_brightness 75% ;;
          100%) set_brightness 100% ;;
        esac
        ;;
      "Volume")
        current=$(wpctl get-volume @DEFAULT_AUDIO_SINK@ | awk '{printf "%.0f%%", $2 * 100}')
        sub=$(printf "0%%\n25%%\n50%%\n75%%\n100%%" | ${walker} --dmenu -p "Volume ($current)")
        case "$sub" in
          0%) wpctl set-volume @DEFAULT_AUDIO_SINK@ 0% ;;
          25%) wpctl set-volume @DEFAULT_AUDIO_SINK@ 25% ;;
          50%) wpctl set-volume @DEFAULT_AUDIO_SINK@ 50% ;;
          75%) wpctl set-volume @DEFAULT_AUDIO_SINK@ 75% ;;
          100%) wpctl set-volume @DEFAULT_AUDIO_SINK@ 100% ;;
        esac
        ;;
      "Scale")
        current=$(hyprctl monitors -j | ${pkgs.jq}/bin/jq -r '.[0].scale')
        sub=$(printf "2.0\n1.9\n1.8\n1.7\n1.6\n1.5\n1.4\n1.3\n1.2\n1.1\n1.0" | ${walker} --dmenu -p "Scale ($current)")
        [[ -n "$sub" ]] && set_scale "$sub"
        ;;
      "Start Jellyfin"|"Stop Jellyfin")
        toggle_jellyfin "$choice"
        ;;
      "Enable Spoof"|"Disable Spoof")
        systemctl start toggle-spoof
        # Wait for NM to fully reconnect before reading MAC
        for _ in $(seq 1 30); do
          [ "$(${pkgs.networkmanager}/bin/nmcli -t -f STATE general 2>/dev/null)" = "connected" ] && break
          sleep 0.5
        done
        mac=$(cat /sys/class/net/wl*/address 2>/dev/null | head -1 || echo "unknown")
        if [ -f /run/spoof-enabled ]; then
          spoof_host=$(cat /run/spoof-hostname 2>/dev/null || echo "unknown")
          ${pkgs.libnotify}/bin/notify-send -u critical "Network Spoof Enabled" "Hostname: $spoof_host\n\nMAC: $mac"
        else
          ${pkgs.libnotify}/bin/notify-send -u critical "Network Spoof Disabled" "Hostname: $(hostname)\n\nMAC: $mac"
        fi
        ;;
    esac
  '';

  # Move noctalia bar between top and bottom
  noctalia-bar-move = pkgs.writeShellScriptBin "noctalia-bar-move" ''
    cur=$(noctalia config export 2>/dev/null | grep -m1 '^position' | cut -d'"' -f2)
    [ "$cur" = top ] && new=bottom || new=top
    printf '[bar.main]\nposition = "%s"\n' "$new" > "$HOME/.config/noctalia/overrides.toml"
    noctalia msg config-reload
    hyprctl eval "bar_position = \"$new\"; apply_gaps()"
  '';

  # Voice-to-text using whisper-cpp
  # First press starts recording, second press stops and transcribes
  voice-input = pkgs.writeShellScriptBin "voice-input" ''
    MODEL_DIR="$HOME/.local/share/whisper"
    MODEL="$MODEL_DIR/ggml-base.en.bin"
    RECORDING="/tmp/voice-input.wav"

    # Download model if not present
    if [[ ! -f "$MODEL" ]]; then
      mkdir -p "$MODEL_DIR"
      ${pkgs.libnotify}/bin/notify-send -u low "Downloading speech model..." "This only happens once"
      ${pkgs.curl}/bin/curl -L -o "$MODEL" \
        "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.en.bin"
    fi

    if pgrep -f "pw-record.*voice-input" > /dev/null; then
      # Stop recording and transcribe
      pkill -f "pw-record.*voice-input"
      sleep 0.2
      ${pkgs.libnotify}/bin/notify-send -u low "Transcribing..."
      text=$(${pkgs.whisper-cpp}/bin/whisper-cli -m "$MODEL" -f "$RECORDING" -np 2>/dev/null \
        | sed 's/^\[[^]]*\] *//' \
        | grep -v '^[[:space:]]*$' \
        | tr '\n' ' ' \
        | sed 's/  */ /g; s/^ *//; s/ *$//')
      rm -f "$RECORDING"
      if [[ -n "$text" ]]; then
        ${pkgs.wtype}/bin/wtype "$text"
      fi
    else
      # Start recording
      ${pkgs.libnotify}/bin/notify-send -u low "Recording... Press Super+/ to stop"
      ${pkgs.pipewire}/bin/pw-record --target=@DEFAULT_SOURCE@ "$RECORDING" &
    fi
  '';
in

{
  home.packages = [
    pkgs.whisper-cpp
    pkgs.wtype
    noctalia-bar-move
    remind
    toggle-menu
    voice-input
  ];

  systemd.user.tmpfiles.rules = [
    "d %h/Pictures/Screenshots 0755 - - -"
  ];

  # Symlink Lua config files into ~/.config/hypr/
  xdg.configFile = {
    "hypr/hyprland.lua".source = ./hyprland/init.lua;
    "hypr/settings.lua".source = ./hyprland/settings.lua;
    "hypr/monitors.lua".source = ./hyprland/monitors.lua;
    "hypr/rules.lua".source = ./hyprland/rules.lua;
    "hypr/binds.lua".source = ./hyprland/binds.lua;
    "hypr/autostart.lua".source = ./hyprland/autostart.lua;
    "hypr/events.lua".source = ./hyprland/events.lua;
    "hypr/context.lua".source = contextLua;
  };

  wayland.windowManager.hyprland = {
    enable = true;
    package = pkgs.hyprland;
    plugins = [
      pkgs.hyprlandPlugins.hypr-dynamic-cursors
    ];
    systemd.enable = false; # UWSM handles session targets and env export; HM's version would conflict
    configType = "lua";
  };
}
