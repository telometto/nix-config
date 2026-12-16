{ pkgs }:
let
  specs = import ../lib/security-log-archive-alerts.nix;
  accessContracts = import ./service-access-audit.nix { inherit pkgs; };
  frameSources = import ./service-access-audit-frames.nix { inherit pkgs; };
  rules = pkgs.writeText "security-log-archive-alerts.json" (
    builtins.toJSON {
      groups = [
        {
          name = "security-log-archive";
          rules = map (s: {
            alert = s.uid;
            inherit (s) expr;
            for = s.hold;
            labels.severity = s.severity;
          }) specs;
        }
      ];
    }
  );
  cases = pkgs.writeText "security-log-archive-alert-tests.json" (
    builtins.toJSON {
      rule_files = [ rules ];
      evaluation_interval = "1m";
      tests = [
        {
          interval = "1m";
          input_series = [
            {
              series = "security_log_archive_host_audit_enabled";
              values = "1+0x15";
            }
            {
              series = "security_log_archive_host_status_timestamp";
              values = "0+60x15";
            }
            {
              series = "security_log_archive_host_status_status_complete";
              values = "1+0x15";
            }
            {
              series = "security_log_archive_host_status_kernel_enabled";
              values = "1+0x15";
            }
            {
              series = "security_log_archive_host_status_active_plugins";
              values = "1+0x15";
            }
            {
              series = "security_log_archive_host_watches_status_complete";
              values = "1+0x15";
            }
            {
              series = "security_log_archive_host_watches_timestamp";
              values = "0+60x15";
            }
            {
              series = "security_log_archive_host_watches_failed";
              values = "0+0x15";
            }
            {
              series = "security_log_archive_host_status_kernel_lost";
              values = "1+0x15";
            }
          ];
          alert_rule_test = [
            {
              eval_time = "15m";
              alertname = "security-archive-host-loss";
              exp_alerts = [ { exp_labels.severity = "critical"; } ];
            }
            {
              eval_time = "15m";
              alertname = "security-archive-host-status";
              exp_alerts = [ ];
            }
          ];
        }
        {
          interval = "1m";
          input_series = [
            {
              series = "security_log_archive_host_audit_enabled";
              values = "0+0x15";
            }
            {
              series = "security_log_archive_host_status_timestamp";
              values = "0+0x15";
            }
            {
              series = "security_log_archive_host_status_status_complete";
              values = "0+0x15";
            }
            {
              series = "security_log_archive_host_watches_timestamp";
              values = "0+0x15";
            }
            {
              series = "security_log_archive_host_watches_failed";
              values = "1+0x15";
            }
            {
              series = "security_log_archive_host_status_kernel_lost";
              values = "1+0x15";
            }
          ];
          alert_rule_test = [
            {
              eval_time = "15m";
              alertname = "security-archive-host-loss";
              exp_alerts = [ ];
            }
            {
              eval_time = "15m";
              alertname = "security-archive-host-status";
              exp_alerts = [ ];
            }
          ];
        }
        {
          interval = "1m";
          input_series = [
            {
              series = "security_log_archive_search_enabled";
              values = "0+0x15";
            }
            {
              series = "security_log_archive_search_watermark_seconds";
              values = "0+0x15";
            }
            {
              series = "security_log_archive_search_oldest_pending_age_seconds";
              values = "900+0x15";
            }
          ];
          promql_expr_test = [
            {
              inherit ((builtins.elemAt specs 6)) expr;
              eval_time = "15m";
              exp_samples = [ ];
            }
          ];
        }
        {
          interval = "1m";
          input_series = [
            {
              series = "security_log_archive_search_enabled";
              values = "1+0x15";
            }
            {
              series = "security_log_archive_search_watermark_seconds";
              values = "0+0x15";
            }
            {
              series = "security_log_archive_search_oldest_pending_age_seconds";
              values = "0+0x15";
            }
            {
              series = "vl_data_size_bytes{job=\"service-access-logs\",type=\"storage\"}";
              values = "85+0x15";
            }
            {
              series = "vl_max_disk_space_usage_bytes{job=\"service-access-logs\"}";
              values = "100+0x15";
            }
          ];
          promql_expr_test = [
            {
              inherit ((builtins.elemAt specs 6)) expr;
              eval_time = "15m";
              exp_samples = [
                {
                  labels = "{}";
                  value = 900;
                }
              ];
            }
            {
              inherit ((builtins.elemAt specs 7)) expr;
              eval_time = "15m";
              exp_samples = [
                {
                  labels = "{}";
                  value = 0.85;
                }
              ];
            }
          ];
        }
        {
          interval = "1m";
          input_series = [
            {
              series = "security_log_archive_buffer_bytes";
              values = "0+0x15";
            }
            {
              series = "security_log_archive_buffer_limit_bytes";
              values = "100+0x15";
            }
            {
              series = "security_log_archive_paused";
              values = "0+0x15";
            }
            {
              series = "security_log_archive_loss_timestamp_seconds";
              values = "0+0x15";
            }
          ];
          promql_expr_test = [
            {
              inherit ((builtins.elemAt specs 2)) expr;
              eval_time = "15m";
              exp_samples = [ ];
            }
            {
              inherit ((builtins.elemAt specs 3)) expr;
              eval_time = "15m";
              exp_samples = [ ];
            }
            {
              inherit ((builtins.elemAt specs 4)) expr;
              eval_time = "15m";
              exp_samples = [ ];
            }
          ];
        }
        {
          interval = "1m";
          input_series = [
            {
              series = "security_log_archive_buffer_bytes";
              values = "95+0x15";
            }
            {
              series = "security_log_archive_buffer_limit_bytes";
              values = "100+0x15";
            }
            {
              series = "security_log_archive_paused";
              values = "1+0x15";
            }
            {
              series = "security_log_archive_loss_timestamp_seconds";
              values = "600+0x15";
            }
          ];
          promql_expr_test = [
            {
              inherit ((builtins.elemAt specs 2)) expr;
              eval_time = "15m";
              exp_samples = [
                {
                  labels = "{}";
                  value = 0.95;
                }
              ];
            }
            {
              inherit ((builtins.elemAt specs 4)) expr;
              eval_time = "15m";
              exp_samples = [
                {
                  labels = "{}";
                  value = 300;
                }
              ];
            }
          ];
          alert_rule_test = [
            {
              eval_time = "15m";
              alertname = "security-archive-paused";
              exp_alerts = [ { exp_labels.severity = "critical"; } ];
            }
          ];
        }
        {
          interval = "1m";
          input_series = [
            {
              series = "security_log_archive_paused";
              values = "1+0x5 0+0x15";
            }
            {
              series = "security_log_archive_buffer_bytes";
              values = "95+0x5 0+0x15";
            }
            {
              series = "security_log_archive_buffer_limit_bytes";
              values = "100+0x21";
            }
          ];
          alert_rule_test = [
            {
              eval_time = "15m";
              alertname = "security-archive-paused";
              exp_alerts = [ ];
            }
          ];
        }
      ];
    }
  );
in
assert builtins.deepSeq accessContracts.cases true;
pkgs.runCommand "security-log-archive-tests"
  {
    nativeBuildInputs = [
      pkgs.python3
      pkgs.restic
      pkgs.rclone
      pkgs.prometheus.cli
      pkgs.victorialogs
      pkgs.nodejs
    ];
  }
  ''
    mkdir -p source/packages/security-log-archive source/tests
    cp ${../packages/security-log-archive/archive.py} source/packages/security-log-archive/archive.py
    cp ${../packages/security-log-archive/model.py} source/packages/security-log-archive/model.py
    cp ${../packages/security-log-archive/access.py} source/packages/security-log-archive/access.py
    cp ${./security_log_archive_test.py} source/tests/security_log_archive_test.py
    cp ${./security_log_archive_integration.py} source/tests/security_log_archive_integration.py
    cp ${./service_access_audit_test.py} source/tests/service_access_audit_test.py
    cp ${./service_access_audit_runtime.py} source/tests/service_access_audit_runtime.py
    mkdir -p source/dashboards/host/blizzard
    cp ${../dashboards/host/blizzard/service-access-audit.json} source/dashboards/host/blizzard/service-access-audit.json
    python source/tests/security_log_archive_test.py
    python source/tests/security_log_archive_integration.py
    python source/tests/service_access_audit_test.py
    # Parse the actual generated unit flags, including snapshot expiry. The
    # disposable server below overrides storage and resource limits for tests.
    mkdir credentials
    printf public-disposable-backend-password > credentials/backend-password
    ${
      pkgs.lib.replaceStrings [ "%d" ] [ "$PWD/credentials" ] accessContracts.serverCommand
    } -help >/dev/null 2>&1
    python source/tests/service_access_audit_runtime.py --victorialogs ${pkgs.victorialogs}/bin/victoria-logs
    node ${./service_access_audit_frames.cjs} ${frameSources} source/dashboards/host/blizzard/service-access-audit.json
    promtool check rules ${rules}
    promtool test rules ${cases}
    touch $out
  ''
