# Upstream module audit

The review used the root inputs in [flake.lock](../flake.lock) at `23e7d8fd`,
including [NixOS 26.11][nixos] and [Home Manager 26.11][hm]. It covered modules,
host overrides, packages, guest and container definitions, and shared helpers.
The checklist records what the pins support today. Some options predate the
local implementation.

## Migration checklist

- [x] **Steam game transfers** — [Gaming](../modules/programs/gaming.nix) passes
  `sys.programs.gaming.steam.openSteamLanPorts` to
  [`programs.steam.localNetworkGameTransfers.openFirewall`][steam].
  The previous input rules allowed TCP and UDP on 27031–27036 and 27040.
  With Steam enabled, opting in now allows UDP 27036 for discovery and
  TCP 27040 for data. No checked-in host opts in. These are global firewall
  openings without a LAN source restriction. Remote Play and dedicated servers
  remain separate options. Warcraft III keeps its own rules.
- [x] **NVIDIA** — [Driver settings](../modules/hardware/nvidia.nix) use
  `hardware.nvidia.moduleParams` for the framebuffer fallback. NixOS already
  sets it with modesetting on drivers from 545 onward. The
  [GPU exporter](../modules/services/prometheus-exporters.nix) delegates to
  [`services.prometheus.exporters.nvidia-gpu`][gpu]. The wildcard listener stays in place. The
  existing module still accepts the package, port and firewall switch. NixOS locates the driver utility and runs the unit with a dynamic
  user and its default restart policy. The old unit ran as root.
- [x] **Plymouth** — [Boot settings](../modules/boot/plymouth.nix) leave
  `splash` to `boot.plymouth.enable`. The quiet boot preferences remain local.
- [x] **Dashboards** — [Grafana](../modules/services/grafana.nix) and
  [Glance](../modules/services/glance.nix) forward `openFirewall`. The rule
  follows the final `server.http_port` or `server.port`, even if extra
  settings override the wrapper port.
- [x] **Exportarr** — [The exporter wrapper](../modules/services/arr-exporter.nix)
  passes `openFirewall` to the [Prometheus exporter module][exporters].
  It emits backend-specific rules. On iptables, inspect `extraCommands`
  alongside `allowedTCPPorts` when checking the scrape ports.
- [x] **Guest service ports** — Use each service's `openFirewall` with the
  registry port in [the Arr factory](../vms/mkArrVm.nix), Actual, Ombi,
  Seerr, Tautulli, SearxNG and FlareSolverr. This covers the FlareSolverr
  instance in Prowlarr and the unused standalone definition. Immich already
  enabled its native option, so its second rule was redundant.
- [x] **Existing local switches** — Brave, Firefox, qBittorrent and SABnzbd
  guests reuse their wrappers' firewall options. WireGuard already enabled
  its wrapper. This removes duplicate guest declarations while preserving
  both browser ports, the torrent TCP and UDP ports and separate VPN routing.
- [x] **Prowlarr** — Remove the unstable `dotnetCorePackages` overlay from
  [the guest](../vms/prowlarr.nix). The primary pin supplies SDK 10.0.405
  for Prowlarr 3.2.1.5871.
- [x] **Traefik** — Use `services.traefik.staticConfigOptions` directly in
  the [wrapper](../modules/services/traefik.nix) and host. The old
  `static.settings` pass-through and unused `dynamic.dir` are gone.
  Keep `dynamic.files` to merge contributions into the single file that
  [NixOS configures][traefik].

## Customizations retained

- **Networking** — Prometheus server, VictoriaMetrics, Paperless, Gitea,
  Matrix Synapse and NFS lack matching switches for the local port sets.
  Mealie, Firefly and Paperless guests expose proxy listeners. AdGuard's
  switch only covers its UI. Interface restrictions, NAT and guest isolation
  still require separate policy.
- **Downloaders and media** — The native qBittorrent firewall covers TCP
  only. The local units also preserve existing state, shared group access
  and the downloader sandbox. Test both downloaders against existing data
  before replacing their units. Unpackerr still needs the archive mode
  patch. Jellyfin's transcoding options manage encoding settings, leaving
  driver selection, device access and the web extension to local code.
- **Identity and services** — Gitea's MinIO file options target global
  storage. This deployment scopes credentials to LFS. Matrix Authentication
  Service has native credentials and database options, but migration must
  preserve runtime configuration assembly and database initialization.
  Proton Mail Bridge upstream starts in a graphical user session. The
  headless service needs its own state and startup sequence.
- **Desktop and Home Manager** — The [Codex merger][merger] preserves mode
  but lacks the local ownership and ACL checks. The pinned autotidy module
  still uses deprecated platform aliases and lacks the local YAML settings
  interface. The SSH agent lacks the KWallet readiness and key discovery
  logic. Flatpak lacks equivalent remote management. Plasma Login lacks
  the SDDM Num Lock option.
- **Package and lifecycle workarounds** — Grafana's Prometheus plugin is
  still 13.2.5, below the local 13.2.6 threshold. Keep the RustDesk fork
  pending matching DRM capture and greeter support. The pinned MicroVM
  installer still skips existing flake directories in its update path.
  Keep the atomic reference update. Commented overlays and disabled
  module examples do not affect evaluation.

## Verification

- [x] Compare effective TCP and UDP openings across 17 guest configurations,
  including all six exporter rules. Check the standalone FlareSolverr
  definition separately.
- [x] Compare Traefik's evaluated static and dynamic settings for the host
  and wrapper with the previous configuration.
- [x] Evaluate [module options](../tests/upstream-module-options.nix) and
  [guest profiles](../tests/microvm-guest-profiles.nix) with public inputs.
- [ ] On a configured machine, check hardware access with the NVIDIA exporter
  and test an actual Steam transfer between two LAN clients. The public
  fixtures exercise configuration only.

[exporters]: https://github.com/NixOS/nixpkgs/blob/2b3e32f383b898dd2d63f0133062d3f176925674/nixos/modules/services/monitoring/prometheus/exporters.nix#L350-L354
[gpu]: https://github.com/NixOS/nixpkgs/blob/2b3e32f383b898dd2d63f0133062d3f176925674/nixos/modules/services/monitoring/prometheus/exporters/nvidia-gpu.nix
[hm]: https://github.com/nix-community/home-manager/tree/aa0a6b14241f00d344e1a56a9992a61be71b335a/modules
[merger]: https://github.com/nix-community/home-manager/blob/aa0a6b14241f00d344e1a56a9992a61be71b335a/modules/lib/generators.nix#L1088-L1230
[nixos]: https://github.com/NixOS/nixpkgs/tree/2b3e32f383b898dd2d63f0133062d3f176925674/nixos/modules
[steam]: https://github.com/NixOS/nixpkgs/blob/2b3e32f383b898dd2d63f0133062d3f176925674/nixos/modules/programs/steam.nix#L234-L265
[traefik]: https://github.com/NixOS/nixpkgs/blob/2b3e32f383b898dd2d63f0133062d3f176925674/nixos/modules/services/web-servers/traefik.nix#L14-L28
