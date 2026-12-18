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
        metrics_path = "/logs/metrics";
        scheme = "https";
        tls_config.ca_file = "/var/lib/service-access-logs-auth/certificate.pem";
        basic_auth = {
          username = "reader";
          password_file = "/var/lib/service-access-logs-auth/reader-password";
        };
        static_configs = [ { targets = [ "127.0.0.1:${toString cfg.localSearch.port}" ]; } ];
      }
    ];
    grafana = {
      plugins = with pkgs.grafanaPlugins; [ victoriametrics-logs-datasource ];
      provision.datasources = [
        {
          name = "Service access logs";
          uid = "service-access-logs";
          type = "victoriametrics-logs-datasource";
          url = "https://127.0.0.1:${toString cfg.localSearch.port}";
          access = "proxy";
          basicAuth = true;
          basicAuthUser = "reader";
          secureJsonData.basicAuthPassword = "$__file{/var/lib/service-access-logs-auth/reader-password}";
          jsonData.tlsAuthWithCACert = true;
          secureJsonData.tlsCACert = "$__file{/var/lib/service-access-logs-auth/certificate.pem}";
          isDefault = false;
        }
      ];
      provision.dashboards.host-access-audit = dashboards.custom.host-access-audit;
    };
  };
}
