# Hyprland window manager configuration: thin Nix shim that generates context.lua
# with Stylix colors and Nix store paths, symlinks Lua config files, and packages
# helper shell scripts (noctalia-bar-move, voice-input).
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
