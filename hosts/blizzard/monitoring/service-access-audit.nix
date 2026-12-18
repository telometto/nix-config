{
  config,
  lib,
  consts,
  pkgs,
  ...
}:
let
  cfg = config.sys.services.securityLogArchive;
  files = config.services.traefik.dynamic.files;
  routerServices = lib.foldl' (
    result: file:
    result
    // lib.mapAttrs' (name: router: lib.nameValuePair "${name}@file" (router.service or "unmapped")) (
      file.settings.http.routers or { }
    )
  ) { } (builtins.attrValues files);
  instances = config.sys.virtualisation.microvm.instances;
  registry = import ../../../vms/vm-registry.nix { inherit consts; };
  dashboards = import ../../../lib/grafana-dashboards.nix { inherit lib pkgs; };
in
{
  # Capacity, provider isolation and independent restore remain acceptance
  # gates. This role must not be enabled by a documentation-only rollout.
  sys.services = {
    securityLogArchive.localSearch = {
      enable = false;
      maxDiskBytes = null;
    };
    prometheus.extraScrapeConfigs = lib.mkIf cfg.localSearch.enable [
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
    grafana = lib.mkIf cfg.localSearch.enable {
      plugins = with pkgs.grafanaPlugins; [ victoriametrics-logs-datasource ];
      provision = {
        datasources = [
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
        dashboards.service-access-audit = dashboards.custom.service-access-audit;
        dashboards.host-access-audit = lib.mkIf cfg.localSearch.hostSecurity (
          dashboards.hostAccessAudit { requestHistory = true; }
        );
      };
    };
  };
  environment.etc."security-log-archive/access-coverage.json".text = builtins.toJSON {
    version = 1;
    collectionEnabled = cfg.enable;
    localSearchEnabled = cfg.localSearch.enable;
    inherit routerServices;
    workloads = lib.mapAttrs (name: instance: {
      enabled = instance.enable;
      guestAddress = instance.ip;
      guestPort = registry.${name}.port;
      publication = {
        enabled = instance.publication.enable;
        hostname = instance.publication.hostname;
      };
      hostPortForwards = instance.portForward.ports;
      directRequestCollection = false;
      proxyRequestCollection = cfg.enable && instance.publication.enable;
    }) instances;
    gaps = [
      "Direct guest and forwarded host-port requests need service-local collectors"
      "Cloudflare edge-denied or cache-served requests need eligible HTTP export"
      "Proxy records preserve observed socket peers; Cloudflare client IP and identity are unverified"
      "HTTP metadata does not reconstruct application-internal actions"
    ];
  };
}
