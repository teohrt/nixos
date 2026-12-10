{ pkgs, ... }:
let
  configFile = pkgs.writeText "alchemist-config.toml" ''
    [appearance]
    active_theme_id = "cascade"

    [updates]
    channel = "stable"
    auto_check = true
    check_interval_hours = 24

    [transcode]
    size_reduction_threshold = 0.3
    min_bpp_threshold = 0.1
    min_file_size_mb = 50
    concurrent_jobs = 1
    threads = 0
    quality_profile = "balanced"
    output_codec = "av1"
    allow_fallback = true
    hdr_mode = "preserve"
    tonemap_algorithm = "hable"
    tonemap_peak = 1000.0
    tonemap_desat = 0.2
    subtitle_mode = "copy"

    [transcode.stream_rules]
    strip_audio_by_title = []
    keep_audio_languages = ["eng"]
    keep_only_default_audio = false

    [hardware]
    allow_cpu_fallback = true
    cpu_preset = "medium"
    allow_cpu_encoding = true

    [scanner]
    directories = ["/media"]
    watch_enabled = true
    extra_watch_dirs = []
    aggressive_directory_pruning = false

    [notifications]
    enabled = false
    allow_local_notifications = false
    targets = []
    daily_summary_time_local = "09:00"
    notify_on_complete = false
    notify_on_failure = false
    quiet_hours_enabled = false
    quiet_hours_start_local = "22:00"
    quiet_hours_end_local = "08:00"

    [files]
    delete_source = true
    output_extension = "mp4"
    output_suffix = ""
    replace_strategy = "replace"

    [schedule]
    windows = []

    [quality]
    enable_vmaf = false
    min_vmaf_score = 90.0
    revert_on_low_quality = true

    [system]
    monitoring_poll_interval = 2.0
    conversion_upload_limit_gb = 8
    conversion_download_retention_hours = 1
    min_free_space_gb = 3
    enable_telemetry = false
    log_retention_days = 30
    metrics_enabled = false
    engine_mode = "balanced"
    https_only = false
    trusted_proxies = []
    arr_path_translations = []
    log_format = "text"
  '';
in
{
  virtualisation.oci-containers.backend = "docker";
  virtualisation.oci-containers.containers.alchemist = {
    image = "ghcr.io/bybrooklyn/alchemist:latest";
    ports = [ "3001:3000" ];
    volumes = [
      "/srv/alchemist/config:/app/config"
      "/srv/alchemist/data:/app/data"
      "/srv/data/media:/media"
      "/srv/alchemist/temp:/tmp"
    ];
    environment = {
      ALCHEMIST_CONFIG_PATH = "/app/config/config.toml";
      ALCHEMIST_DB_PATH = "/app/data/alchemist.db";
      PUID = "1000";
      PGID = "1000";
    };
  };

  systemd.services.alchemist-seed-config = {
    description = "Seed Alchemist config from Nix store";
    wantedBy = [ "multi-user.target" ];
    before = [ "docker-alchemist.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      install -m 0644 -o 1000 -g 1000 ${configFile} /srv/alchemist/config/config.toml
    '';
  };

  systemd.tmpfiles.rules = [
    "d /srv/alchemist 0755 root root -"
    "d /srv/alchemist/config 0755 1000 1000 -"
    "d /srv/alchemist/data 0755 1000 1000 -"
    "d /srv/alchemist/temp 0755 1000 1000 -"
  ];

  networking.firewall.allowedTCPPorts = [ 3001 ];
}
