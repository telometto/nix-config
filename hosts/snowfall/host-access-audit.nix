{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.sys.services.securityLogArchive;
  dashboards = import ../../lib/grafana-dashboards.nix { inherit lib pkgs; };
in
{
  sys.security.hostAccessAudit.enable = false;
  sys.services = lib.mkIf cfg.localSearch.enable {
    prometheus.extraScrapeConfigs = [
      {
        job_name = "service-access-logs";
        static_configs = [ { targets = [ "127.0.0.1:${toString cfg.localSearch.port}" ]; } ];
      }
    ];
    grafana = {
      plugins = [ pkgs.grafanaPlugins.victoriametrics-logs-datasource ];
      provision.datasources = [
        {
          name = "Service access logs";
          uid = "service-access-logs";
          type = "victoriametrics-logs-datasource";
          url = "http://127.0.0.1:${toString cfg.localSearch.port}";
          access = "proxy";
          isDefault = false;
        }
      ];
      provision.dashboards.host-access-audit = dashboards.custom.host-access-audit;
    };
  };
}
