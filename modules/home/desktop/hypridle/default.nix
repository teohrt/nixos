# Idle management: screensaver, screen lock, DPMS, and suspend timers.
# Screensaver uses terminaltexteffects (tte) for animated text effects.
{ pkgs, pkgs-unstable, ... }:
let
  # Runs inside the screensaver terminal — loops tte with random effects.
  # Exits on any keypress or when the window loses focus.
  screensaverCmd = pkgs.writeShellScriptBin "screensaver-cmd" ''
    EFFECTS=(beams binarypath blackhole bouncyballs bubbles burn colorshift crumble
             decrypt errorcorrect expand fireworks highlight laseretch middleout
             orbittingvolley overflow pour rain rings scattered slice slide spotlights
             spray swarm sweep synthgrid unstable vhstape waves wipe)

    screensaver_in_focus() {
      hyprctl activewindow -j | ${pkgs.jq}/bin/jq -e '.class == "screensaver"' >/dev/null 2>&1
    }

    exit_screensaver() {
      hyprctl keyword cursor:invisible false &>/dev/null || true
      pkill -x tte 2>/dev/null
      pkill -f "class=screensaver" 2>/dev/null
      exit 0
    }

    trap exit_screensaver SIGINT SIGTERM SIGHUP SIGQUIT

    printf '\033]11;rgb:00/00/00\007'
    hyprctl keyword cursor:invisible true &>/dev/null

    while true; do
      effect="''${EFFECTS[$((RANDOM % ''${#EFFECTS[@]}))]}"
      ${pkgs-unstable.terminaltexteffects}/bin/tte \
        --input-file ${./screensaver.txt} \
        --frame-rate 120 --canvas-width 0 --canvas-height 0 \
        --anchor-canvas c --anchor-text c \
        --no-eol --reuse-canvas \
        "$effect" &
      tte_pid=$!

      while kill -0 "$tte_pid" 2>/dev/null; do
        if read -n1 -t 1 || ! screensaver_in_focus; then
          exit_screensaver
        fi
      done
    done
  '';

  # Toggles the screensaver on/off via a state file and notifies the user.
  toggleScreensaver = pkgs.writeShellScriptBin "toggle-screensaver" ''
    STATE="$HOME/.local/state/screensaver-off"
    if [ -f "$STATE" ]; then
      rm "$STATE"
      ${pkgs.libnotify}/bin/notify-send --urgency=low "Screensaver" "Screensaver enabled"
    else
      mkdir -p "$(dirname "$STATE")"
      touch "$STATE"
      ${pkgs.libnotify}/bin/notify-send --urgency=low "Screensaver" "Screensaver disabled"
    fi
  '';

  # Noctalia's caffeine prefers logind idle inhibitors over Wayland ones.
  # Hypridle only sees Wayland idle inhibitors (via Hyprland), so it ignores
  # logind entirely. This script bridges the gap by checking systemd-inhibit
  # for active idle blockers before each timeout fires.
  idleInhibited = pkgs.writeShellScriptBin "idle-inhibited" ''
    ${pkgs.systemd}/bin/systemd-inhibit --list --no-pager 2>/dev/null | \
      ${pkgs.gawk}/bin/awk -F' *' '/idle.*block/ { found=1 } END { exit !found }'
  '';

  # Launches the screensaver terminal on every connected monitor.
  # Exits silently if the screensaver has been toggled off.
  launchScreensaver = pkgs.writeShellScriptBin "launch-screensaver" ''
    [ -f "$HOME/.local/state/screensaver-off" ] && exit 0
    hyprctl clients -j | ${pkgs.jq}/bin/jq -e 'any(.[]; .class == "screensaver")' >/dev/null 2>&1 && exit 0

    focused=$(hyprctl monitors -j | ${pkgs.jq}/bin/jq -r '.[] | select(.focused == true).name')

    for m in $(hyprctl monitors -j | ${pkgs.jq}/bin/jq -r '.[] | .name'); do
      hyprctl dispatch "hl.dsp.focus({monitor = \"$m\"})"
      hyprctl dispatch "hl.dsp.exec_cmd(\"kitty --class=screensaver -o background=#000000 -o cursor=#000000 -o cursor_trail=0 -o font_size=18 -e screensaver-cmd\")"
    done

    hyprctl dispatch "hl.dsp.focus({monitor = \"$focused\"})"
  '';
in
{
  home.packages = [
    idleInhibited
    screensaverCmd
    launchScreensaver
    toggleScreensaver
  ];

  desktop.toggleMenu.entries.screensaver = {
    label = "echo Screensaver";
    run = "${launchScreensaver}/bin/launch-screensaver";
  };

  services.hypridle = {
    enable = true;
    settings = {
      general = {
        lock_cmd = "noctalia msg session lock";
        before_sleep_cmd = "loginctl lock-session";
        after_sleep_cmd = "sleep 1 && hyprctl dispatch dpms on";
        inhibit_sleep = 3;
      };

      listener = [
        {
          timeout = 150; # 2.5 min — launch screensaver (skipped if already locked)
          on-timeout = "${idleInhibited}/bin/idle-inhibited || { noctalia msg status 2>/dev/null | grep -q '\"locked\"' && true || ${launchScreensaver}/bin/launch-screensaver; }";
        }
        {
          timeout = 151; # immediately after screensaver — lock screen
          on-timeout = "${idleInhibited}/bin/idle-inhibited || loginctl lock-session";
        }
        {
          timeout = 330; # 5.5 min — keyboard backlight off
          on-timeout = "brightnessctl -sd '*::kbd_backlight' set 0";
          on-resume = "brightnessctl -rd '*::kbd_backlight'";
        }
        {
          timeout = 330; # 5.5 min — screen off
          on-timeout = "hyprctl dispatch dpms off";
          on-resume = "hyprctl dispatch dpms on && brightnessctl -r";
        }
        {
          timeout = 600; # 10 min — suspend
          on-timeout = "${idleInhibited}/bin/idle-inhibited || systemctl suspend";
        }
      ];
    };
  };
}
