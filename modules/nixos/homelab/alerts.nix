# Phone alerts through ntfy.sh. Every 5 minutes, collect what's wrong: failed
# units, plus whatever `homelab.alerts.checks` prints. Alert when that changes,
# daily while it lasts, and once when it clears.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.homelab.alerts;
  inherit (config.networking) hostName;

  # homelab-notify <title>, with the message on stdin. The topic works like a
  # password, so curl gets the URL from a file descriptor, not its arguments.
  homelab-notify = pkgs.writeShellApplication {
    name = "homelab-notify";
    runtimeInputs = [ pkgs.curl ];
    text = ''
      topic=$(< ${config.sops.secrets."ntfy_topic".path})
      curl --fail --silent --show-error --output /dev/null \
        --max-time 20 --retry 3 \
        --header "Title: ${hostName}: $1" --header "Priority: ''${2:-high}" \
        --data-binary @- \
        --config <(printf 'url = "https://ntfy.sh/%s"\n' "$topic")
    '';
  };

  check = pkgs.writeShellApplication {
    name = "homelab-alerts";
    runtimeInputs = [
      homelab-notify
      pkgs.coreutils
      pkgs.findutils
      pkgs.gawk
      config.systemd.package
    ];
    text = ''
      # Must print the same text while nothing changes: a difference is a new alert.
      problems() {
        systemctl list-units --state=failed --plain --no-legend |
          awk '{ gsub(/\\x2d/, "-", $1); print "Failed: " $1 }'
        ${cfg.checks}
      }

      # What the last alert said. Written only once it has been sent, so a
      # failed send is retried on the next run.
      sent=$STATE_DIRECTORY/sent
      now=$(problems)

      if [[ -n $now ]]; then
        if [[ ! -e $sent || $now != "$(< "$sent")" || -n $(find "$sent" -mmin +1435) ]]; then
          homelab-notify "needs attention" <<< "$now"
          printf '%s\n' "$now" > "$sent"
        fi
      elif [[ -e $sent ]]; then
        homelab-notify "all clear" default <<< "The earlier problems are gone."
        rm "$sent"
      fi
    '';
  };
in
{
  options.homelab.alerts = {
    checks = lib.mkOption {
      type = lib.types.lines;
      default = "";
      description = "Shell commands that print one line per problem, and nothing when all is well.";
    };
    notify = lib.mkOption {
      type = lib.types.package;
      readOnly = true;
      default = homelab-notify;
      description = "Sends an alert: homelab-notify <title>, message on stdin.";
    };
  };

  config = {
    sops.secrets."ntfy_topic".sopsFile = ../../../secrets/homelab.yaml;

    environment.systemPackages = [ homelab-notify ];

    systemd = {
      services.homelab-alerts = {
        description = "Alert about failed units and other problems";
        serviceConfig = {
          Type = "oneshot";
          ExecStart = lib.getExe check;
          StateDirectory = "homelab-alerts";
          TimeoutStartSec = "3min";
        };
      };
      timers.homelab-alerts = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          # Starting with a data disk missing takes about 4 minutes.
          OnBootSec = "6min";
          OnUnitInactiveSec = "5min";
        };
      };
    };
  };
}
