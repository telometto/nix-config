## Service Modules

`sys.services.*` is the option namespace for all self-hosted services. Modules
live in `modules/services/` and are auto-loaded by
[system-loader.nix](../../system-loader.nix) — no manual imports needed.

### Module pattern

```nix
{ lib, config, ... }:
let cfg = config.sys.services.<name>; in
{
  options.sys.services.<name>.enable = lib.mkEnableOption "...";
  config = lib.mkIf cfg.enable { ... };
}
```

Most modules expose additional options (port, openFirewall, data directory,
secrets references, etc.) alongside the mandatory `enable` flag.

The custom qBittorrent/SABnzbd units enable the shared downloader sandbox by
default. Declare extra save/media/work paths in `sandbox.extraReadWritePaths`;
the owning guests retain their existing `/data` share. See
[R-13 hardening and compatibility gates](../../docs/downloader-hardening.md).

The six Arr entry files use [`lib/arr-service.nix`](../../lib/arr-service.nix)
and share upstream port/exporter metadata in
[`lib/arr-services.nix`](../../lib/arr-services.nix). Deployment ports still
come from `consts.ports.vm` through the VM registry. Brave and Firefox use
[`lib/linuxserver-browser.nix`](../../lib/linuxserver-browser.nix); Firefox's
file-transfer options and identity policy stay in its own entry file.
[`lib/grafana-alerts.nix`](../../lib/grafana-alerts.nix) shares query models;
each alert owner retains its expressions, rule IDs, timing and no-data policy.

The `service-families` flake check exercises disabled/overridden Arr modules,
browser network modes, credential pairing and temporary credential rendering.
The `identity-oidc` check exercises opt-in Gitea/MAS coexistence, protected
runtime secret paths and the pinned MAS parser; see
[identity preparation](../../docs/identity-oidc-preparation.md).
The `grafana-alerts` check validates the rendered alert models, including the
archive's opt-in configuration, and runs Cloudflare health-query fixtures.

______________________________________________________________________

### Service catalog

Rows marked **Host wrapper** describe retained `sys.services.*` modules for
host consumers. Their linked VM configurations use library profiles and native
`services.*` options; configure those guests in `vms/`. See the
[MicroVM deployment note](#microvm-deployment-note) for the boundary.

#### Media — PVR / Arr stack

| Module file | Option prefix | Typical location | Purpose |
|-------------|--------------|-----------------|---------|
| [sonarr.nix](sonarr.nix) | `sys.services.sonarr` | Host wrapper; [VM config](../../vms/sonarr.nix) | TV show PVR |
| [radarr.nix](radarr.nix) | `sys.services.radarr` | Host wrapper; [VM config](../../vms/radarr.nix) | Movie PVR |
| [prowlarr.nix](prowlarr.nix) | `sys.services.prowlarr` | Host wrapper; [VM config](../../vms/prowlarr.nix) | Indexer aggregator |
| [bazarr.nix](bazarr.nix) | `sys.services.bazarr` | Host wrapper; [VM config](../../vms/bazarr.nix) | Subtitle management |
| [readarr.nix](readarr.nix) | `sys.services.readarr` | Host wrapper; [VM config](../../vms/readarr.nix) | Books PVR |
| [lidarr.nix](lidarr.nix) | `sys.services.lidarr` | Host wrapper; [VM config](../../vms/lidarr.nix) | Music PVR |
| [qbittorrent.nix](qbittorrent.nix) | `sys.services.qbittorrent` | MicroVM (WG-routed) | Torrent client |
| [cross-seed.nix](cross-seed.nix) | `sys.services.cross-seed` | MicroVM | Automatic complete-content cross-seeding; [provisioning](../../docs/cross-seed.md) |
| [sabnzbd.nix](sabnzbd.nix) | `sys.services.sabnzbd` | MicroVM (WG-routed) | Usenet client |
| [unpackerr.nix](unpackerr.nix) | `sys.services.unpackerr` | Host (blizzard) | Arr-aware torrent archive extraction; [provisioning](../../docs/unpackerr.md) |
| [ombi.nix](ombi.nix) | `sys.services.ombi` | Host wrapper; [VM config](../../vms/ombi.nix) | Media request portal (legacy) |
| [seerr.nix](seerr.nix) | `sys.services.seerr` | Host wrapper; [VM config](../../vms/overseerr.nix) | Media request portal; [migration](../../docs/seerr.md) |
| [tautulli.nix](tautulli.nix) | `sys.services.tautulli` | Host wrapper; [VM config](../../vms/tautulli.nix) | Plex statistics |
| [jellyfin.nix](jellyfin.nix) | `sys.services.jellyfin` | Host → MicroVM (blizzard) | Staged media server migration; [Jellyfin operations](../../docs/jellyfin-vps.md) |
| [plex.nix](plex.nix) | `sys.services.plex` | Host (blizzard) | Plex media server |

#### Finance and Productivity

| Module file | Option prefix | Typical location | Purpose |
|-------------|--------------|-----------------|---------|
| [firefly.nix](firefly.nix) | `sys.services.firefly` | MicroVM | Firefly III personal finance |
| [actual.nix](actual.nix) | `sys.services.actual` | Host wrapper; [VM config](../../vms/actual.nix) | Actual Budget (personal finance) |
| [paperless.nix](paperless.nix) | `sys.services.paperless` | MicroVM | Document management and shared runtime-key interface ([ingestion preparation](../../docs/paperless-mail-preparation.md)) |
| [protonmail-bridge.nix](protonmail-bridge.nix) | `sys.services.protonmail-bridge` | Host | Proton Mail IMAP/SMTP bridge |
| [glance.nix](glance.nix) | `sys.services.glance` | Blizzard | [Personal dashboard](../../docs/glance.md) |

#### Identity and Matrix

| Module file | Option prefix | Typical location | Purpose |
|-------------|--------------|-----------------|---------|
| [matrix-synapse.nix](matrix-synapse.nix) | `sys.services.matrix-synapse` | MicroVM | Matrix homeserver |
| [matrix-authentication-service.nix](matrix-authentication-service.nix) | `sys.services.matrix-authentication-service` | MicroVM | OIDC provider for Matrix |

#### Observability

| Module file | Option prefix | Typical location | Purpose |
|-------------|--------------|-----------------|---------|
| [grafana.nix](grafana.nix) | `sys.services.grafana` | Hosts | Dashboards, alerting and opt-in service-local [OIDC coexistence](../../docs/grafana-oidc.md) |
| [grafana-cloud.nix](grafana-cloud.nix) | `sys.services.grafanaCloud` | Host | Grafana Cloud remote-write config |
| [grafana-pushover.nix](grafana-pushover.nix) | `sys.services.grafanaPushover` | Host | Pushover alert contact point |
| [blackbox.nix](blackbox.nix) | `sys.services.blackbox` | Host | Public HTTP/TLS availability probes ([runbook](../../docs/blackbox-monitoring.md)) |
| [cloudflare-metrics.nix](cloudflare-metrics.nix) | `sys.services.cloudflareMetrics` | Host (blizzard) | Cloudflare HTTP analytics and Access authentication Prometheus collector ([runbook](../../docs/cloudflare-metrics.md)) |
| [prometheus.nix](prometheus.nix) | `sys.services.prometheus` | Host (blizzard) | Metrics collection |
| [prometheus-exporters.nix](prometheus-exporters.nix) | `sys.services.prometheusExporters` | Host + VMs | System metrics exporters |
| [victoriametrics.nix](victoriametrics.nix) | `sys.services.victoriametrics` | Host (blizzard) | Long-term time-series storage with optional SOPS-backed HTTP Basic Authentication |
| [victoriametrics-remote-write.nix](victoriametrics-remote-write.nix) | `sys.services.victoriametricsRemoteWrite` | Host | Authenticated remote-write forwarding |
| [arr-exporter.nix](arr-exporter.nix) | `sys.services.arrExporter` | MicroVM | Prometheus exporter for Arr stack |
| [electricity-price-exporter.nix](electricity-price-exporter.nix) | `sys.services.electricityPriceExporter` | Host | Nord Pool electricity price exporter |
| [scrutiny.nix](scrutiny.nix) | `sys.services.scrutiny` | Host (blizzard) | Disk health monitoring; consumes the root-only `scrutiny/token` SOPS secret as a service credential for local InfluxDB ([runbook](../../docs/scrutiny.md)) |

Grafana includes the Prometheus data-source plugin, which also serves
VictoriaMetrics. The local [package](../../packages/grafana-prometheus/default.nix)
pins the fixed 13.2.6 release with catalog hashes while the lockfile supplies an
older version, addressing [CVE-2026-106472](https://grafana.com/security/security-advisories/cve-2026-106472/).
Once nixpkgs supplies 13.2.6 or newer, that package is used directly. Plugins in
`sys.services.grafana.plugins` are installed alongside it.
`checks.<system>.grafana-plugins` checks the rendered plugin directory for the
required manifests, executable backends and the minimum fixed Prometheus version.

#### Infrastructure and Reverse Proxy

| Module file | Option prefix | Typical location | Purpose |
|-------------|--------------|-----------------|---------|
| [traefik.nix](traefik.nix) | `sys.services.traefik` | Host (blizzard) | Reverse proxy and TLS termination |
| [cloudflared.nix](cloudflared.nix) | `sys.services.cloudflared` | Host (blizzard) | Cloudflare Tunnel daemon |
| [cloudflare-access-ip-updater.nix](cloudflare-access-ip-updater.nix) | `sys.services.cloudflareAccessIpUpdater` | Host | Updates Cloudflare Access IP lists |
| [crowdsec.nix](crowdsec.nix) | `sys.services.crowdsec` | Host (blizzard) | Collaborative intrusion detection |

#### Network and DNS

| Module file | Option prefix | Typical location | Purpose |
|-------------|--------------|-----------------|---------|
| [adguardhome.nix](adguardhome.nix) | `sys.services.adguardhome` | MicroVM | DNS sinkhole / ad blocker |
| [tailscale.nix](tailscale.nix) | `sys.services.tailscale` | Host + VMs | Mesh VPN |
| [wireguard.nix](wireguard.nix) | `sys.services.wireguard` | MicroVM | WireGuard VPN gateway |
| [resolved.nix](resolved.nix) | `sys.services.resolved` | Host + VMs | systemd-resolved DNS stub |
| [nfs.nix](nfs.nix) | `sys.services.nfs` | Host (blizzard) | NFS server/client |
| [samba.nix](samba.nix) | `sys.services.samba` | Host (blizzard) | SMB/Windows file sharing |

#### Storage

| Module file | Option prefix | Typical location | Purpose |
|-------------|--------------|-----------------|---------|
| [zfs.nix](zfs.nix) | `sys.services.zfs` | Host (blizzard) | ZFS pool management |
| [sanoid.nix](sanoid.nix) | `sys.services.sanoid` | Host (blizzard) | ZFS snapshot policies |
| [seaweedfs.nix](seaweedfs.nix) | `sys.services.seaweedfs` | Host | Distributed object storage |

#### Security and Backup

| Module file | Option prefix | Typical location | Purpose |
|-------------|--------------|-----------------|---------|
| [microvm-borgbackup.nix](microvm-borgbackup.nix) | `sys.services.microvmBorgbackup` | Host | Facts-only ZFS/MicroVM lifecycle and independent Borg jobs ([contract](../../docs/microvm-borgbackup.md)) |
| [borgbackup.nix](borgbackup.nix) | `sys.services.borgbackup` | Host + VMs | Deduplicating off-site backup |
| [security-log-archive.nix](security-log-archive.nix) | `sys.services.securityLogArchive` | Blizzard + Snowfall | Disabled append-only security-log archive, independent recovery, host/request search and separate critical retention |
| [ups.nix](ups.nix) | `sys.services.ups` | Host (blizzard) | UPS monitoring (NUT) |

#### System

| Module file | Option prefix | Typical location | Purpose |
|-------------|--------------|-----------------|---------|
| [openssh.nix](openssh.nix) | `sys.services.openssh` | Host + VMs | SSH server |
| [maintenance.nix](maintenance.nix) | `sys.services.maintenance` | Host + VMs | Periodic cleanup tasks |
| [auto-upgrade.nix](auto-upgrade.nix) | `sys.services.autoUpgrade` | Servers | Automatic flake upgrades |
| [timesyncd.nix](timesyncd.nix) | `sys.services.timesyncd` | Host + VMs | NTP via systemd-timesyncd |
| [flatpak.nix](flatpak.nix) | `sys.services.flatpak` | Desktops | Flatpak application sandbox |
| [pipewire.nix](pipewire.nix) | `sys.services.pipewire` | Desktops | PipeWire audio/video |
| [printing.nix](printing.nix) | `sys.services.printing` | Desktops | CUPS printing |
| [cockpit.nix](cockpit.nix) | `sys.services.cockpit` | Host (blizzard) | Web-based admin console |
| [teamviewer.nix](teamviewer.nix) | `sys.services.teamviewer` | Desktops | Remote desktop access |
| [vscode-server.nix](vscode-server.nix) | `sys.services.vscode-server` | Desktops | NixOS-compatible VS Code Server patching |

#### Containerized Browsers and Search

| Module file | Option prefix | Typical location | Purpose |
|-------------|--------------|-----------------|---------|
| [searx.nix](searx.nix) | `sys.services.searx` | MicroVM | SearXNG meta-search engine |
| [flaresolverr.nix](flaresolverr.nix) | `sys.services.flaresolverr` | MicroVM | Cloudflare bypass for indexers |
| [brave.nix](brave.nix) | `sys.services.brave` | MicroVM (WG-routed) | Containerized Brave browser |
| [firefox.nix](firefox.nix) | `sys.services.firefox` | MicroVM (WG-routed) | Containerized Firefox browser |

#### Photo Management

| Module file | Option prefix | Typical location | Purpose |
|-------------|--------------|-----------------|---------|
| [immich.nix](immich.nix) | `sys.services.immich` | MicroVM | Self-hosted photo library |

#### Git Forge

| Module file | Option prefix | Typical location | Purpose |
|-------------|--------------|-----------------|---------|
| [gitea.nix](gitea.nix) | `sys.services.gitea` | MicroVM | Self-hosted Git forge |

#### Workflow Automation

| Module file | Option prefix | Typical location | Purpose |
|-------------|--------------|-----------------|---------|
| [trigger.nix](trigger.nix) | `sys.services.trigger` | MicroVM | Trigger.dev v4 background job and workflow platform |

> **Note:** `sys.services.trigger` runs the full Trigger.dev v4 stack (webapp, supervisor, Postgres, Redis, ClickHouse, ElectricSQL, MinIO, Docker registry) via Docker Compose inside a dedicated MicroVM. Docker is enabled only within this VM; the host continues to use Podman/Quadlet. All internal service ports are bound to `127.0.0.1` inside the VM — only the webapp port (11080) is exposed on the bridge for Traefik.

______________________________________________________________________

### MicroVM deployment note

Most Arr-stack, search, finance, Matrix, Paperless, Gitea, and Immich services
run inside MicroVMs rather than directly on the host. All guest constructors
and shared infrastructure come from the required `nix-microvms` library;
`vms/<name>.nix` supplies deployment policy and service settings.

The six Arr guests, Actual, Ombi, Tautulli and Seerr select library profiles
through `microvmServices.*` and configure native NixOS `services.*` options.
Their retained `modules/services/` wrappers are available for host consumers;
editing those wrappers does not configure these guests. The six Arr entry
files share [`vms/mkArrVm.nix`](../../vms/mkArrVm.nix).

AdGuard selects a library profile for persistence while still importing its
local `adguardhome.nix` wrapper. Specialized guests such as Matrix, Paperless,
Gitea and Immich retain local service composition. See
[reusable library integration](../../vms/README.md#reusable-library-integration)
for profile selection, native overrides and the policies owned by this repository.

See [vms/README.md](../../vms/README.md) for the full VM inventory, IP
addressing, network topology, and deployment details.

______________________________________________________________________

### Related

- [Grafana dashboards library](../../lib/grafana-dashboards.nix)
- [Traefik helper library](../../lib/traefik.nix)
- [Custom dashboards](../../dashboards/)
