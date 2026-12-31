# Noctalia v5: bar, launcher, notifications, lock screen, OSD, polkit_agent, clipboard management.
# Replaces waybar, walker, swaync, hyprlock, polkit_gnome, swayosd, and swww/mpvpaper.
# Hypridle is kept separately for the custom tte screensaver.
{
  lib,
  pkgs,
  noctalia,
  ...
}:
{
  imports = [ noctalia.homeModules.default ];

  programs.noctalia = {
    enable = true;

    settings = {
      audio.enable_overdrive = true;

      bar.main = {
        position = "top";
        scale = 1.3;
        hover_highlight = false;
        capsule = true;
        background_opacity = 0.0;
        widget_spacing = 20;
        radius = 0;
        margin_edge = 15;
        margin_ends = 0;
        margin_opposite_edge = 15;
        shadow = false;
        capsule_padding = 15.0;
        capsule_radius = 21;
        capsule_thickness = 1.0;
        start = [
          "workspaces"
        ];
        center = [
          "battery"
          "clock"
          "notifications"
        ];
        end = [
          "recorder"
          "cpu"
          "ram"
          "bluetooth"
          "volume"
          "privacy"
          "network"
        ];
      };

      control_center = {
        sidebar = "none";
        sidebar_section = "none";
        calendar.show_events_card = true;
      };

      theme = {
        mode = "dark";
        source = "builtin";
        builtin = "Nord";
      };

      location.auto_locate = true;

      plugins.enabled = [
        "noctalia/wallhaven"
        "noctalia/screen_recorder"
        "local/privacy"
      ];

      plugin_settings = {
        "noctalia/screen_recorder" = {
          video_source = "focused";
        };
        "noctalia/wallhaven" = {
          browser_placement = "floating";
          browser_position = "center";
        };
        "local/privacy" = {
          info_placement = "floating";
          info_open_near_click = true;
        };
      };

      dock.enabled = false;
      desktop_widgets.enabled = true;
      lockscreen_widgets.enabled = false;

      notification = {
        show_actions = true;
        show_app_name = false;
        position = "top_center";
        offset_x = 30;
        offset_y = 30;
        scale = 1.3;
      };

      osd = {
        position = "top_center";
        offset_y = 20;
        kinds.media = false;
      };

      shell = {
        polkit_agent = true;
        external_ip_enabled = true;
        animation.speed = 1.6;
        screenshot.directory = "/home/trace/Pictures/Screenshots";
        panel = {
          open_near_click_control_center = true;
          transparency_mode = "solid";
          borders = false;
          floating_offset = 30;
          control_center_placement = "floating";
          clipboard_placement = "floating";
          session_placement = "floating";
          wallpaper_placement = "floating";
          wallpaper_position = "center";
        };
        session.actions = [
          {
            action = "lock";
            shortcut = "1";
            enabled = true;
            countdown_seconds = 0.0;
            variant = "default";
          }
          {
            action = "logout";
            shortcut = "2";
            enabled = true;
            countdown_seconds = 0.0;
            variant = "default";
          }
          {
            action = "reboot";
            shortcut = "4";
            enabled = true;
            countdown_seconds = 0.0;
            variant = "default";
          }
          {
            action = "shutdown";
            shortcut = "5";
            enabled = true;
            countdown_seconds = 0.0;
            variant = "destructive";
          }
        ];
      };

      widget = {
        recorder.type = "noctalia/screen_recorder:recorder";
        privacy.type = "local/privacy:status";
        clock = {
          format = "{:%-I:%M %p}";
          anchor = true;
        };
        control-center.custom_image = "${pkgs.nixos-icons}/share/icons/hicolor/scalable/apps/nix-snowflake.svg";
        control-center.custom_image_colorize = true;
        cpu.show_value = false;
        ram = {
          stat = "ram_pct";
          show_value = false;
        };
        battery = {
          display_mode = "graphic";
          show_label = false;
          scale = 0.7;
        };
        network.show_label = false;
        volume.show_label = false;
        sysmon = {
          visualization = "graph";
          glyph = "cpu-usage";
          show_value = false;
        };
        workspaces = {
          focused_color = "outline";
          occupied_color = "on_tertiary";
          empty_color = "on_tertiary";
          scale = 1.3;
        };
      };
    };
  };

  xdg.dataFile = {
    "noctalia/plugins/privacy/plugin.toml".source = ./noctalia-plugins/privacy/plugin.toml;
    "noctalia/plugins/privacy/widget.luau".source = ./noctalia-plugins/privacy/widget.luau;
    "noctalia/plugins/privacy/panel.luau".source = ./noctalia-plugins/privacy/panel.luau;
  };

  # Let Noctalia use its own theming (builtin Nord, own wallpaper/fonts);
  # disable Stylix's hyprpaper and noctalia targets (the latter added in 26.11).
  stylix.targets.hyprpaper.enable = lib.mkForce false;
  stylix.targets.noctalia.enable = lib.mkForce false;
}
