## Grafana Dashboards

JSON dashboard definitions for Grafana provisioning.

### Structure

```
dashboards/
├── shared/              # Dashboards usable across hosts
│   ├── arr-services.json
│   ├── electricity-prices.json
│   ├── power-consumption.json
│   └── service-availability.json
└── host/
    └── blizzard/        # Host-specific dashboards
        ├── zfs-overview.json
        ├── cloudflare-overview.json
        ├── power-consumption-historical.json
        └── ups-monitoring.json
```

### Shared Dashboards

| Dashboard | Description | Data Source |
|-----------|-------------|-------------|
| [arr-services.json](shared/arr-services.json) | \*arr stack service metrics (Sonarr/Radarr/Prowlarr/etc.) | arr-exporter |
| [electricity-prices.json](shared/electricity-prices.json) | Energy pricing visualization | Electricity price exporter |
| [power-consumption.json](shared/power-consumption.json) | Real-time power usage | Smart plug metrics |
| [service-availability.json](shared/service-availability.json) | Public HTTP/TLS blackbox probe health | Prometheus blackbox exporter |

### Host-Specific Dashboards

#### Blizzard

| Dashboard | Description | Data Source |
|-----------|-------------|-------------|
| [zfs-overview.json](host/blizzard/zfs-overview.json) | ZFS pool health and usage | ZFS exporter |
| [cloudflare-overview.json](host/blizzard/cloudflare-overview.json) | Cloudflare HTTP analytics, Access authentication activity, and collector health | Cloudflare metrics collector |
| [service-access-audit.json](host/blizzard/service-access-audit.json) | Disabled opt-in: daily origin request summaries, chronological detail and collection health; [coverage and activation gates](../docs/service-access-audit.md) | Dedicated access VictoriaLogs; local Prometheus for health |
| [power-consumption-historical.json](host/blizzard/power-consumption-historical.json) | Historical power analysis | Prometheus/VictoriaMetrics |
| [ups-monitoring.json](host/blizzard/ups-monitoring.json) | UPS status and battery | NUT exporter |

### Usage

Dashboards are referenced in host configurations via
[lib/grafana-dashboards.nix](../lib/grafana-dashboards.nix):

```nix
let
  grafanaDashboards = import ./lib/grafana-dashboards.nix { inherit lib pkgs; };
in
{
  sys.services.grafana.provision.dashboards = {
    inherit (grafanaDashboards.custom)
      zfs-overview
      cloudflare-overview
      service-availability
      power-consumption
      ups-monitoring;
  };
}
```

### Creating a New Dashboard

1. **Design in Grafana UI** — Build and test your dashboard interactively

1. **Export JSON** — Dashboard Settings → JSON Model → Copy

1. **Save to appropriate location:**

   - `dashboards/shared/` for multi-host dashboards
   - `dashboards/host/<hostname>/` for host-specific dashboards

1. **Register in library** — Add to `custom` in
   [lib/grafana-dashboards.nix](../lib/grafana-dashboards.nix):

   ```nix
   custom = {
     my-dashboard = ../dashboards/shared/my-dashboard.json;
   };
   ```

1. **Provision in host config** — Reference in
   `sys.services.grafana.provision.dashboards`

### Dashboard Guidelines

- Use variables for data source selection
- Include documentation panels explaining metrics
- Set appropriate refresh intervals
- Use consistent color schemes across dashboards
- Test with actual data before committing

### Related

- [Grafana service module](../modules/services/grafana.nix)
- [Grafana dashboards library](../lib/grafana-dashboards.nix)
- [Prometheus exporters](../modules/services/prometheus-exporters.nix)
