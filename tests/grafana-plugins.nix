{ pkgs }:
let
  cfg =
    (import (pkgs.path + "/nixos/lib/eval-config.nix") {
      inherit pkgs;
      system = pkgs.stdenv.hostPlatform.system;
      modules = [
        ../modules/services/grafana.nix
        ../modules/services/traefik.nix
        {
          system.stateVersion = "26.11";
          sys.services.grafana = {
            enable = true;
            plugins = [ pkgs.grafanaPlugins.victoriametrics-logs-datasource ];
            provision.datasources = [
              {
                name = "Prometheus";
                uid = "prometheus";
                type = "prometheus";
                url = "http://127.0.0.1:11009";
              }
            ];
          };
        }
      ];
    }).config;
in
pkgs.runCommand "grafana-plugin-availability" { nativeBuildInputs = [ pkgs.jq ]; } ''
  # Check the actual plugin directory rendered by the NixOS module. A valid
  # datasource declaration alone cannot make its missing backend available.
  for plugin_id in prometheus victoriametrics-logs-datasource; do
    plugin_dir="${cfg.services.grafana.settings.paths.plugins}/$plugin_id"
    jq -e --arg id "$plugin_id" \
      '.id == $id and .backend == true and (.executable | length > 0)' \
      "$plugin_dir/plugin.json" >/dev/null
    plugin_executable="$(jq -r '.executable' "$plugin_dir/plugin.json")"
    found_backend=false
    for backend in "$plugin_dir/$plugin_executable"_*; do
      if [ -f "$backend" ] && [ -x "$backend" ]; then
        found_backend=true
      fi
    done
    test "$found_backend" = true
  done

  # CVE-2026-106472 is fixed in the standalone Prometheus plugin from 13.2.6.
  prometheus_version="$(jq -er '.info.version' \
    "${cfg.services.grafana.settings.paths.plugins}/prometheus/plugin.json")"
  test "$(printf '%s\n' 13.2.6 "$prometheus_version" | sort -V | head -n1)" = 13.2.6
  touch "$out"
''
