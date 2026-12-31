# Desktop environment: Hyprland compositor, greetd login, PipeWire audio, Bluetooth, printing.
{
  lib,
  pkgs,
  username,
  ...
}:
let
  hyprctl = "${pkgs.hyprland}/bin/hyprctl";

  greeterInit = pkgs.writeShellScript "greeter-init" ''
    log=/var/log/regreet/greeter-monitors.log

    # Log what the greeter's Hyprland sees
    echo "=== initial ===" > "$log"
    ${hyprctl} monitors >> "$log" 2>&1

    # If lid is closed, disable the laptop panel
    if grep -q closed /proc/acpi/button/lid/LID0/state 2>/dev/null; then
      echo "=== lid closed, disabling eDP-1 ===" >> "$log"
      ${hyprctl} keyword monitor eDP-1,disable >> "$log" 2>&1
    fi

    echo "=== after lid check ===" >> "$log"
    ${hyprctl} monitors >> "$log" 2>&1

    # Seed regreet state on first run
    mkdir -p /var/lib/regreet
    test -f /var/lib/regreet/state.toml || \
      printf 'last_user = "${username}"\n\n[user_to_last_sess]\n${username} = "Hyprland (uwsm-managed)"\n' \
        > /var/lib/regreet/state.toml

    ${pkgs.regreet}/bin/regreet
    ${hyprctl} dispatch exit
  '';

  greeterConfig = pkgs.writeText "greetd-hyprland.conf" ''
    # External monitors: normal setup
    monitor = , preferred, auto, 1

    # Laptop display mirrors the external monitor when both are connected;
    # falls back to standalone when undocked (mirror target absent)
    monitor = eDP-1, preferred, auto, 1, mirror, DP-1

    misc {
      disable_hyprland_logo = true
      disable_splash_rendering = true
      disable_hyprland_guiutils_check = true
      force_default_wallpaper = 0
    }

    animations {
      enabled = false
    }

    exec-once = ${greeterInit}
  '';
in
{
  programs = {
    # Hyprland Wayland compositor
    hyprland = {
      enable = true;
      withUWSM = true;
      xwayland.enable = true;
    };

    # KDE Partition Manager — must be the NixOS module (not a user package) so its
    # polkit action and root D-Bus helper get registered; exfatprogs adds exFAT support.
    partition-manager.enable = true;
  };

  environment.systemPackages = [ pkgs.exfatprogs ];

  # Stylix manages regreet theming via default_session.command, but we use a custom
  # Hyprland-based greeter session for multi-monitor support, so disable that target.
  stylix.targets.regreet.enable = false;

  # Login manager — greetd with Hyprland as greeter compositor for multi-monitor support
  services.greetd = {
    enable = true;
    settings = {
      default_session = {
        command = "${pkgs.dbus}/bin/dbus-run-session ${pkgs.hyprland}/bin/start-hyprland -- --config ${greeterConfig}";
        user = "greeter";
      };
      initial_session = {
        # -g -1: don't wait for the system graphical.target. It is held up by
        # tailscaled and the NAS mount, which the desktop doesn't need.
        command = "${pkgs.uwsm}/bin/uwsm start -g -1 -e -D Hyprland hyprland.desktop";
        user = username;
      };
    };
  };

  # Prevent nixos-rebuild switch from killing the active graphical session.
  # greetd restart kills the login session; UWSM unit restarts trigger
  # OnSuccess=wayland-session-shutdown.target which tears down the compositor.
  # New configs take effect on next reboot instead.
  systemd = {
    services.greetd = {
      stopIfChanged = false;
      restartIfChanged = false;
      # The default, "idle", holds greetd back until boot jobs finish (5s max)
      # to keep boot messages off a text greeter. Wi-Fi, tailscaled and the
      # NAS mount always use up the full 5s, and we auto-login to Hyprland.
      serviceConfig.Type = lib.mkForce "simple";
    };
    # At boot, home-manager's dconf step runs on a throwaway dbus-run-session
    # bus. GIO then autostarts gvfs on it, and with no XDG_RUNTIME_DIR,
    # gvfsd-fuse mounts at ~/.gvfs. When the temporary bus exits, gvfsd-fuse
    # crashes and leaves a dead mount ("Transport endpoint is not connected"
    # in file managers). Keep GIO local-only during activation.
    services."home-manager-${username}".environment.GIO_USE_VFS = "local";
    user.services."wayland-wm@" = {
      overrideStrategy = "asDropin";
      restartIfChanged = false;
      stopIfChanged = false;
      enableDefaultPath = false;
    };
    user.services."wayland-session-bindpid@" = {
      overrideStrategy = "asDropin";
      restartIfChanged = false;
      stopIfChanged = false;
      enableDefaultPath = false;
    };
  };

  # XDG portal for Hyprland
  xdg.portal = {
    enable = true;
    extraPortals = [
      pkgs.xdg-desktop-portal-gtk
    ];
    # explicitly route screensharing/remotedesktop to hyprland portal, everything else to gtk
    config.common = {
      "org.freedesktop.impl.portal.ScreenCast" = "hyprland";
      "org.freedesktop.impl.portal.RemoteDesktop" = "hyprland";
      default = [ "gtk" ];
    };
  };

  # Bluetooth
  hardware.bluetooth.enable = true;
  hardware.bluetooth.settings = {
    General = {
      # Enables AAC codec negotiation, battery reporting, and other modern features
      Experimental = true;
      # Disable auto-pairing - require explicit pairing via TUI
      JustWorksRepairing = "never";
    };
    Policy = {
      AutoEnable = false;
    };
  };

  # Enable CUPS to print documents.
  services = {
    # regreet greeter — provides config, state dirs, and accounts-daemon
    displayManager.regreet.enable = true;

    printing.enable = true;
    avahi = {
      enable = true;
      nssmdns4 = true; # enables network printer discovery on the local network
    };

    # PipeWire audio
    pipewire = {
      enable = true;
      alsa.enable = true;
      alsa.support32Bit = true;
      pulse.enable = true;
      wireplumber.configPackages = [
        (pkgs.writeTextDir "share/wireplumber/wireplumber.conf.d/51-airpods.conf" ''
          monitor.bluez.properties = {
            # AAC codec for high-quality audio (AirPods' preferred codec)
            bluez5.codecs = [ aac sbc sbc_xq ]
            # mSBC enables wideband audio on the mic (HFP), improving mic quality
            bluez5.enable-msbc = true
            bluez5.enable-hw-volume = true
            # Enable all headset roles so mic and audio both work
            bluez5.headset-roles = [ hsp_hs hsp_ag hfp_hf hfp_ag ]
          }
        '')
      ];
    };

    # Lid switch handled by Hyprland (display toggle + caffeine-gated suspend)
    logind.settings.Login = {
      HandleLidSwitch = "ignore";
      HandleLidSwitchDocked = "ignore";
      HandleLidSwitchExternalPower = "ignore";
    };

    # Battery status daemon (used by Noctalia bar, hypridle for battery-aware behavior)
    upower.enable = true;

    # Power profile switching (power-saver, balanced, performance)
    # Works with Intel P-state and AMD P-state drivers
    power-profiles-daemon.enable = true;
  };

  # PAM integration for lock screens (allows unlocking with user password)
  # Realtime scheduling for PipeWire (low-latency audio)
  security = {
    pam.services.hyprlock = { };
    pam.services.noctalia = { };
    rtkit.enable = true;
  };
}
