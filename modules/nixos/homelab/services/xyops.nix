# xyOps (Cronicle's successor) schedules file mirrors run with rclone.
#
# Jobs come from two places, and they coexist:
#   - homelab.xyops.jobs below: declared in git, pushed into xyOps through its
#     API by xyops-sync on every start. Their event IDs start with "nix", and
#     only those are touched: edits made to them in the UI are reverted, and
#     removing one here deletes it from xyOps.
#   - the xyOps UI: anything made there (pick the "Mirror" plugin) is never
#     touched by Nix and never ends up in git.
{
  pkgs,
  lib,
  config,
  ...
}:
let
  cfg = config.homelab.xyops;
  port = 5522;
  backend = config.homelab.backendPort port; # published on host loopback
  hostname = "xyops"; # the conductor's identity; must stay stable
  # xyOps sits alone on its own docker network and publishes only on host
  # loopback. Containers can't reach host loopback, and no other container
  # shares this network, so only host processes (nginx, xyops-sync) can
  # connect. Docker's port proxy connects to the container from this
  # network's gateway address, which is what sso.json trusts.
  network = "xyops";
  subnet = "172.30.2.0/24";
  gateway = "172.30.2.1";
  base = "http://127.0.0.1:${toString backend}";
  api = "${base}/api/app";
  # Authentik group whose members are xyOps admins (and that authentik.nix
  # lets into every protected app).
  adminGroup = "authentik Admins";

  # Host folders jobs can read and write, mounted at the same path inside the
  # container. /mnt is rslave so shares mounted later (mount-zach-nas, after
  # Tailscale is up) show up without restarting the container.
  dataMounts = [
    "/srv/data:/srv/data"
    "/mnt:/mnt:rslave"
  ];

  # Mirror jobs run as this user, so files they create match the rest of
  # /srv/data (and the uid the SMB share is mounted with).
  jobUid = 1000;
  jobGid = 100;

  # --- the job runner --------------------------------------------------------

  # The "Mirror" plugin's command. xySat (the worker inside the container)
  # runs it with the job as JSON on stdin. Its rclone stats become xyOps's
  # progress bar and status line; everything else lands in the job log.
  # The container sees the host's /nix/store, so this runs as-is in there.
  mirror = pkgs.writeShellApplication {
    name = "xyops-mirror";
    runtimeInputs = [
      pkgs.rclone
      pkgs.jq
      pkgs.coreutils
    ];
    text = ''
      finish() { jq -nc --argjson c "$1" --arg d "$2" '{xy: 1, code: $c, description: $d}'; exit 0; }

      IFS= read -r job || true
      param() { jq -r --arg k "$1" '.params[$k] // empty' <<<"$job"; }
      src=$(param source)
      dst=$(param destination)
      mode=$(param mode)
      flags=$(param flags)
      mode=''${mode:-sync}

      [ -n "$src" ] || finish 1 "No source set"
      [ -n "$dst" ] || finish 1 "No destination set"
      case "$mode" in
        sync | copy) ;;
        *) finish 1 "Unknown mode: $mode (expected sync or copy)" ;;
      esac
      read -ra extra <<<"$flags"

      # No rclone config file: local paths, and connection-string remotes
      # (":smb,host=...:share/dir") if a job ever needs one.
      export HOME=/tmp
      echo "rclone $mode $src -> $dst ''${extra[*]}"

      set +e
      rclone "$mode" "$src" "$dst" \
        --config "" \
        --create-empty-src-dirs \
        --use-json-log --stats 5s --stats-log-level NOTICE \
        "''${extra[@]}" 2>&1 \
        | jq --unbuffered -rR '
            def size: if . >= 1073741824 then "\(. / 1073741824 * 10 | floor / 10) GiB"
              elif . >= 1048576 then "\(. / 1048576 * 10 | floor / 10) MiB"
              else "\(. / 1024 | floor) KiB" end;
            (fromjson? // {msg: .}) as $l
            | if $l.stats then
                $l.stats as $s
                | {xy: 1,
                   progress: (if $s.totalBytes > 0 then $s.bytes / $s.totalBytes else 0 end),
                   status: "\($s.bytes | size) of \($s.totalBytes | size) · \($s.speed | size)/s · \($s.transfers)/\($s.totalTransfers) files"
                     + (if $s.errors > 0 then " · \($s.errors) errors" else "" end)}
                | tojson
              else [$l.level, $l.object, $l.msg] | map(select(. != null and . != "")) | join(": ")
              end'
      rc=''${PIPESTATUS[0]}
      set -e

      case "$rc" in
        0) jq -nc '{xy: 1, code: 0}' ;;
        3) finish 3 "Source or destination directory not found" ;;
        5) finish 5 "Temporary error (retrying may fix it)" ;;
        *) finish "$rc" "rclone exited with code $rc, see the log" ;;
      esac
    '';
  };

  plugin = {
    id = "nixmirror";
    title = "Mirror";
    type = "event";
    enabled = true;
    icon = "folder-sync-outline";
    command = "${mirror}/bin/xyops-mirror";
    uid = jobUid;
    gid = jobGid;
    kill = "all"; # stop rclone too when a job is aborted
    notes = "Managed by Nix (modules/nixos/homelab/services/xyops.nix): edits here are reverted on restart.";
    params = [
      {
        id = "source";
        title = "Source";
        type = "text";
        required = true;
        value = "";
        caption = "Folder to copy from, e.g. /srv/data/media/movies";
      }
      {
        id = "destination";
        title = "Destination";
        type = "text";
        required = true;
        value = "";
        caption = "Folder to copy to, e.g. /mnt/zach_nas/movies";
      }
      {
        id = "mode";
        title = "Mode";
        type = "select";
        value = "Mirror: also delete files missing from the source [sync], Copy: never delete [copy]";
      }
      {
        id = "flags";
        title = "Extra rclone flags";
        type = "text";
        value = "";
        caption = "Optional, e.g. --exclude *.tmp --bwlimit 50M";
      }
    ];
  };

  # --- declared jobs ---------------------------------------------------------

  jobModule =
    { name, ... }:
    {
      options = {
        title = lib.mkOption {
          type = lib.types.str;
          default = name;
          description = "Name shown in xyOps.";
        };
        source = lib.mkOption {
          type = lib.types.str;
          description = "Folder to copy from, as the container sees it.";
        };
        destination = lib.mkOption {
          type = lib.types.str;
          description = "Folder to copy to, as the container sees it.";
        };
        mode = lib.mkOption {
          type = lib.types.enum [
            "sync"
            "copy"
          ];
          default = "sync";
          description = "sync mirrors (deletes extra files at the destination); copy never deletes.";
        };
        flags = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = "Extra rclone flags.";
        };
        schedule = lib.mkOption {
          type = lib.types.nullOr (lib.types.attrsOf (lib.types.listOf lib.types.int));
          default = null;
          example = {
            hours = [ 3 ];
            minutes = [ 0 ];
          };
          description = ''
            When to run, as xyOps schedule fields (years, months, days,
            weekdays, hours, minutes; omitted means "every"). null runs it
            only by hand.
          '';
        };
        enable = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Whether the job is enabled in xyOps.";
        };
      };
    };

  toEvent = name: job: {
    id = "nix${name}";
    inherit (job) title;
    enabled = job.enable;
    category = "general"; # created by xyOps on first start
    targets = [ "main" ]; # the default group: every server, i.e. this container
    algo = "random";
    plugin = plugin.id;
    params = {
      inherit (job) source destination mode;
      flags = lib.concatStringsSep " " job.flags;
    };
    triggers = [
      {
        type = "manual";
        enabled = true;
      }
    ]
    ++ lib.optionals (job.schedule != null) [
      (
        job.schedule
        // {
          type = "schedule";
          enabled = true;
        }
      )
      # Runs missed while alpha or xyOps was down are made up on startup.
      {
        type = "catchup";
        enabled = true;
      }
    ];
    limits = jobLimits;
    notes = "Managed by Nix (homelab.xyops.jobs.${name}): edits here are reverted on restart.";
  };

  # One run at a time, one more waiting behind it, and failed runs retried:
  # rclone skips what already arrived, so a retry carries on where it stopped.
  jobLimits = [
    {
      type = "job";
      enabled = true;
      amount = 1;
    }
    {
      type = "queue";
      enabled = true;
      amount = 1;
    }
    {
      type = "retry";
      enabled = true;
      amount = 5;
      duration = 300;
    }
  ];

  pluginJson = pkgs.writeText "xyops-plugin.json" (builtins.toJSON plugin);
  eventsJson = pkgs.writeText "xyops-events.json" (
    builtins.toJSON (lib.mapAttrsToList toEvent cfg.jobs)
  );

  # --- login through Authentik -----------------------------------------------

  # nginx (authentik.nix) sends Authentik's user headers; xyOps logs that user
  # in, creating the account on first visit. xyOps accepts them only from the
  # whitelisted address, checked against the connection's own source (not a
  # forwarded header): the xyops network's gateway, which only host
  # processes can connect from (see `network` above). That includes any
  # process on alpha that can reach loopback, not just nginx.
  ssoJson = pkgs.writeText "sso.json" (
    builtins.toJSON {
      enabled = true;
      whitelist = [
        gateway
        "::ffff:${gateway}"
      ];
      header_map = {
        username = "x-authentik-username";
        full_name = "x-authentik-name";
        email = "x-authentik-email";
        groups = "x-authentik-groups";
      };
      cleanup_username = false;
      cleanup_full_name = false;
      group_role_separator = "|";
      group_role_map = { };
      # Same group that's let into every protected app (authentik.nix).
      group_privilege_map.${adminGroup} = [ "admin" ];
      replace_roles = false;
      replace_privileges = false;
      admin_bootstrap = "";
      logout_url = "/outpost.goauthentik.io/sign_out";
      command = "";
      preset = "";
    }
  );
in
{
  options.homelab.xyops.jobs = lib.mkOption {
    type = lib.types.attrsOf (lib.types.submodule jobModule);
    default = { };
    example = lib.literalExpression ''
      {
        photos = {
          source = "/srv/data/photos";
          destination = "/mnt/zach_nas/photos";
          schedule = { hours = [ 3 ]; minutes = [ 0 ]; };
        };
      }
    '';
    description = ''
      Mirror jobs kept in git. The attribute name (lowercase letters and
      digits) becomes the xyOps event ID, prefixed with "nix".
    '';
  };

  config = {
    assertions = lib.mapAttrsToList (name: _: {
      assertion = builtins.match "[a-z0-9]+" name != null;
      message = "homelab.xyops.jobs.${name}: names may only use lowercase letters and digits (xyOps IDs).";
    }) cfg.jobs;

    virtualisation.oci-containers.backend = "docker";
    virtualisation.oci-containers.containers.xyops = {
      image = "ghcr.io/pixlcore/xyops:v1.1.23@sha256:bbcecab36f8fb82536480039790f25db7cd4eb27c61990071bc44945a7146dfd";
      inherit hostname;
      # Host loopback only; browsers use :5522 through Authentik (authentik.nix).
      ports = [ "127.0.0.1:${toString backend}:5522" ];
      environment = {
        XYOPS_masters = hostname;
        XYOPS_base_app_url = "http://alpha:${toString port}";
        # Run jobs on a worker (xySat) inside this same container.
        XYOPS_xysat_local = "true";
        TZ = "Etc/UTC";
      };
      volumes = [
        "/srv/xyops/data:/opt/xyops/data"
        "/srv/xyops/conf:/opt/xyops/conf"
        "/srv/xyops/logs:/opt/xyops/logs"
        "${ssoJson}:/opt/xyops/conf/sso.json:ro"
        # Read-only, for the Mirror plugin (rclone and its wrapper).
        "/nix/store:/nix/store:ro"
      ]
      ++ dataMounts;
      extraOptions = [
        "--init"
        "--network=${network}"
      ];
    };

    # oci-containers can't create networks; make sure it exists before xyOps starts.
    systemd.services = {
      init-xyops-network = {
        after = [ "docker.service" ];
        requires = [ "docker.service" ];
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        script = ''
          ${pkgs.docker}/bin/docker network inspect ${network} >/dev/null 2>&1 || \
            ${pkgs.docker}/bin/docker network create --subnet ${subnet} --gateway ${gateway} ${network}
        '';
      };
      docker-xyops = {
        after = [ "init-xyops-network.service" ];
        requires = [ "init-xyops-network.service" ];
      };

      # Pushes the Mirror plugin and the declared jobs into xyOps. It logs in
      # the same way nginx does: over host loopback, so it arrives from the
      # xyops network's gateway, with Authentik-style headers naming a
      # "nix-sync" user in the admin group. xyOps trusts those headers from
      # there (sso.json above), so no API key or password is needed. Containers
      # can't do the same; any host process that can reach loopback can.
      xyops-sync = {
        description = "Sync Nix-declared xyOps plugin and jobs";
        after = [ "docker-xyops.service" ];
        requires = [ "docker-xyops.service" ];
        partOf = [ "docker-xyops.service" ];
        wantedBy = [ "docker-xyops.service" ];
        restartTriggers = [
          pluginJson
          eventsJson
        ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        path = [
          pkgs.curl
          pkgs.jq
        ];
        script = ''
          for _ in $(seq 60); do
            curl -sf --max-time 5 -o /dev/null ${api}/ping && break
            sleep 2
          done

          cookies=$(mktemp)
          trap 'rm -f "$cookies"' EXIT
          curl -sS --fail --max-time 20 -o /dev/null -c "$cookies" \
            -H 'X-Authentik-Username: nix-sync' \
            -H 'X-Authentik-Name: Nix sync' \
            -H 'X-Authentik-Email: nix-sync@localhost' \
            -H ${lib.escapeShellArg "X-Authentik-Groups: ${adminGroup}"} \
            ${base}/
          # Session requests that change things need the session's CSRF token.
          # (Pulled out with grep: this response is large and not always strict JSON.)
          csrf=$(curl -sS --max-time 20 -b "$cookies" -H 'Content-Type: application/json' -d '{}' \
            ${base}/api/user/resume_session | grep -o '"csrf_token":"[0-9a-f]*"' | cut -d'"' -f4 || true)
          if [ -z "$csrf" ]; then
            echo "couldn't log in to xyOps through SSO; see /srv/xyops/logs/SSO.log" >&2
            exit 1
          fi
          # End the session when done, so runs don't pile up sessions.
          trap 'curl -s --max-time 5 -o /dev/null -b "$cookies" -H "X-CSRF-Token: $csrf" -H "Content-Type: application/json" -d "{}" ${base}/api/user/logout; rm -f "$cookies"' EXIT

          req() { curl -sS --max-time 20 -b "$cookies" -H "X-CSRF-Token: $csrf" -H 'Content-Type: application/json' "$@"; }
          # POST $2 to $1; print the response, fail unless xyOps says code 0.
          call() {
            local resp
            resp=$(req -d "$2" ${api}/"$1"/v1)
            if [ "$(jq -r .code <<<"$resp")" != 0 ]; then
              echo "$1 failed: $resp" >&2
              return 1
            fi
            printf '%s' "$resp"
          }
          # Create or update one plugin/event, leaving it alone if it already matches.
          upsert() {
            local kind=$1 obj=$2 id current
            id=$(jq -r .id <<<"$obj")
            current=$(req "${api}/get_$kind/v1?id=$id" | jq -c --arg k "$kind" 'select(.code == 0) | .[$k]' || true)
            if [ -z "$current" ]; then
              call "create_$kind" "$obj" >/dev/null && echo "created $kind $id"
            elif jq -e -n --argjson d "$obj" --argjson c "$current" \
                '$d | to_entries | all(.value == $c[.key])' >/dev/null; then
              echo "$kind $id unchanged"
            else
              call "update_$kind" "$obj" >/dev/null && echo "updated $kind $id"
            fi
          }

          upsert plugin "$(cat ${pluginJson})"

          jq -c '.[]' ${eventsJson} | while read -r event; do
            upsert event "$event"
          done

          # Delete Nix-made events no longer declared. UI-made ones never start with "nix".
          stale=$(req ${api}/get_events/v1 | jq -r --slurpfile want ${eventsJson} \
            '[.rows[].id | select(startswith("nix"))] - [$want[0][].id] | .[]')
          for id in $stale; do
            call delete_event "$(jq -nc --arg id "$id" '{id: $id}')" >/dev/null \
              && echo "deleted event $id" \
              || echo "couldn't delete event $id (is a job running?); will retry next start"
          done
        '';
      };
    };

    systemd.tmpfiles.rules = [
      "d /srv/xyops 0755 root root -"
      "d /srv/xyops/data 0700 root root -"
      "d /srv/xyops/conf 0700 root root -"
      "d /srv/xyops/logs 0755 root root -"
    ];
  };
}
