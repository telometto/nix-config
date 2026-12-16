{ pkgs, lib }:

rec {
  # Fetch dashboard from grafana.com
  fetchGrafanaDashboard =
    {
      gnetId,
      revision,
      hash,
      name ? "grafana-dashboard-${toString gnetId}-rev${toString revision}",
    }:
    pkgs.fetchurl {
      url = "https://grafana.com/api/dashboards/${toString gnetId}/revisions/${toString revision}/download";
      sha256 = hash;
      inherit name;
    };

  # Community dashboards from grafana.com
  community = {
    node-exporter-full = fetchGrafanaDashboard {
      gnetId = 1860;
      revision = 46;
      hash = "sha256-5Y3cXcU11MkB+U2pZIvD49Wue2946Y4YW86LKJlhzqM=";
    };

    kubernetes-cluster = fetchGrafanaDashboard {
      gnetId = 315;
      revision = 3;
      hash = "1yqqcr4ca1hglxr8kq6vrgkbv3jwargax24ciskhm5d9d1pdsipf";
    };
  };

  custom = {
    arr-services = ../dashboards/shared/arr-services.json;
    cloudflare-overview = ../dashboards/host/blizzard/cloudflare-overview.json;
    service-access-audit = ../dashboards/host/blizzard/service-access-audit.json;
    host-access-audit = ../dashboards/shared/host-access-audit.json;
    zfs-overview = ../dashboards/host/blizzard/zfs-overview.json;
    power-consumption = ../dashboards/shared/power-consumption.json;
    power-consumption-historical = ../dashboards/host/blizzard/power-consumption-historical.json;
    ups-monitoring = ../dashboards/host/blizzard/ups-monitoring.json;
    electricity-prices = ../dashboards/shared/electricity-prices.json;
    service-availability = ../dashboards/shared/service-availability.json;
  };

  hostAccessAudit =
    {
      requestHistory ? false,
    }:
    pkgs.writeText "host-access-audit.json" (
      builtins.toJSON (
        (builtins.fromJSON (builtins.readFile custom.host-access-audit))
        // {
          links = lib.optional requestHistory {
            type = "link";
            title = "HTTP request history";
            url = "/d/service-access-audit";
            keepTime = true;
          };
        }
      )
    );

  all = community // custom;
}
