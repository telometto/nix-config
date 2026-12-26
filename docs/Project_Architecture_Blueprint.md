# Project Architecture Blueprint

> **Last verified: 2026-07-31**
>
> **Inventory and validation refreshed: 2026-12-05**
>
> **Project Type:** NixOS Flake Configuration
>
> **Architecture Pattern:** Modular Auto-Loading with Role-Based Composition

______________________________________________________________________

## 1. Executive Summary

This repository implements a modular NixOS flake configuration for physical hosts and MicroVM guests.
See the [public host inventory](../lib/physical-hosts.json), [host overview](../hosts/README.md#hosts-overview)
and [MicroVM inventory](../vms/README.md#inventory) for machines and allocation exceptions.
The design centres on three auto-loading mechanisms that eliminate manual `imports` lists, a
two-namespace option system (`sys.*` / `hm.*`), role files that bundle machine-class defaults,
and layered Home Manager composition that allows fine-grained per-user overrides without
forking configuration.

The diagram below shows how the single entry point (`flake.nix`) fans out to every host and VM
through the loader trio.

```mermaid
flowchart TD
    F[flake.nix / mkHost] --> SL[system-loader.nix]
    F --> HL[host-loader.nix]
    F --> HML[hm-loader.nix]
    SL -->|"imports every .nix"| MOD["modules/**"]
    HL -->|"imports every .nix"| HOST["hosts/<hostname>/**"]
    HML -->|"imports every .nix\nexcluding overrides/"| HOME["home/**"]
    F -->|merged from vms/flake-microvms.nix| VMS["nixosConfigurations.*-vm"]
    HI["lib/physical-hosts.json"] --> F
    F --> HOSTS["physical nixosConfigurations"]
```

______________________________________________________________________

## 2. Flake Structure

### Selected outputs

| Output | Value |
|--------|-------|
| `nixosConfigurations` | Validated physical-host inventory plus guest outputs; see the [inventory](../vms/README.md#inventory) |
| `packages.x86_64-linux.security-log-archive` | Security-log archive tooling |
| `formatter.x86_64-linux` | treefmt wrapper (nixfmt, shfmt, yamlfmt, mdformat, jsonfmt, ruff) |
| `checks.x86_64-linux.formatting` | treefmt formatting check |
| `checks.x86_64-linux.architecture-inventory` | Public host/guest construction and registry/output consistency contracts |
| `checks.x86_64-linux.cloudflare-metrics` | Cloudflare metrics Python unit tests |
| `checks.x86_64-linux.blackbox-observability` | Rendered public HTTP/TLS probe, alert, exporter-hardening, and dashboard contract tests |
| `checks.x86_64-linux.matrix-baseline` | Matrix publication, listener, firewall, routing, authentication, systemd-ordering, service-hardening, and runtime-secret-path contract tests |
| `checks.x86_64-linux.matrix-whatsapp-bridge` | Opt-in Matrix–WhatsApp listener, registration, secret-ownership, PostgreSQL, and systemd contract tests |
| `checks.x86_64-linux.microvm-publication` | Rendered publication contract and failure-case evaluation tests |
| `checks.x86_64-linux.microvm-network-policy` | NixOS integration test for MicroVM identity, lateral, gateway, and bridge isolation |
| `checks.x86_64-linux.sandfly-target` | Sandfly target policy, Tailscale, account, and sudo contract tests |
| `checks.x86_64-linux.scrutiny` | Scrutiny service, secret, and systemd contract tests |
| `checks.x86_64-linux.victoriametrics` | VictoriaMetrics listener, firewall, authentication, client credentials, and startup-order contract tests |
| `devShells.x86_64-linux.default` | nil, nixfmt, deadnix, statix, sops, ssh-to-age |

There are no `homeConfigurations`, `apps`, or `templates` outputs. The table
lists selected checks; `flake.nix` declares the complete check inventory.

### mkHost

`mkHost hostname extraModules` calls `nixpkgs.lib.nixosSystem` and always includes:

| Module | Source |
|--------|--------|
| `./system-loader.nix` | repo |
| `./host-loader.nix` | repo |
| `inputs.disko.nixosModules.disko` | disko input (used by Avalanche's Btrfs layout — see §13) |
| `inputs.hm-stable.nixosModules.home-manager` | home-manager |
| `inputs.sops-nix.nixosModules.sops` | sops-nix |
| `inputs.lanzaboote.nixosModules.lanzaboote` | lanzaboote |
| `inputs.microvm.nixosModules.host` | microvm |
| `inputs.quadlet-nix.nixosModules.quadlet` | quadlet-nix |

`specialArgs` passed to every module: `inputs`, `system`, `VARS`, `consts`, `self`, `hostname`.

[`lib/host-configurations.nix`](../lib/host-configurations.nix) constructs these
hosts from [`lib/physical-hosts.json`](../lib/physical-hosts.json), rejects
invalid/duplicate names and prevents physical hosts from shadowing guest outputs.
CI reads the same public inventory without evaluating the flake.

### Selected flake input groups

The diagram shows selected inputs without duplicating moving channel pins.
Use `flake.nix` and `flake.lock` for the current aliases and revisions.

```mermaid
flowchart LR
    subgraph Core
        NP["nixpkgs (primary)"]
        NPB[nixpkgs-beta]
        NPU[nixpkgs-unstable]
        NPS[nixpkgs-unstable-small]
        NHW[nixos-hardware]
    end
    subgraph Build
        HM[hm-stable]
        SOPS[sops-nix]
        LB[lanzaboote]
        MVM[microvm]
        DISKO[disko]
        QN[quadlet-nix]
        HYP[hyprland]
    end
    subgraph Secrets
        NS[nix-secrets via SSH git]
    end
    subgraph Dev
        TFMT[treefmt-nix]
        NC[nix-colors]
        NUR[nur]
        FC[flake-compat]
        GI[gitignore]
    end
    Core --> F[flake.nix]
    Build --> F
    Secrets --> F
    Dev --> F
    F --> OUT1[nixosConfigurations\nphysical hosts + MicroVM guests]
    F --> OUT2[formatter / checks / devShells]
```

______________________________________________________________________

## 3. Module Architecture

### Directory layout

```
modules/
├── core/           NixOS users, sops bridge, home-users wiring, locale, nix settings, overlays
├── boot/           Plymouth splash, lanzaboote Secure Boot
├── desktop/        base.nix (sys.desktop.flavor enum), flavors/ (gnome, kde, hyprland, cosmic)
├── hardware/       NVIDIA
├── networking/     base, networkd, networkmanager
├── programs/       gaming+Steam, GnuPG, ssh, java, nix-ld
├── security/       secrets, SSH hardening, policy-gated Sandfly target account
├── services/       ~60 service modules (grafana, tailscale, traefik, etc.)
├── storage/        filesystem modules (e.g., filesystems.nix)
├── virtualisation/ microvm host integration
├── role-desktop.nix  desktop role defaults
└── role-server.nix   server role defaults

home/
├── base.nix          shared mkDefaults for all users
├── packages.nix      shared home.packages for all managed users
├── desktop/          gnome, kde, hyprland, xdg modules
├── files/            managed dotfiles and themes
├── programs/         browsers, development, terminal, media, social, gaming, gpg, tools, beets, fastfetch
├── security/         sops HM integration
├── services/         gpgAgent, sshAgent
└── overrides/
    ├── role/         <role>.nix — all HM users on hosts with sys.role.<role>.enable = true
    ├── host/         <hostname>.nix — all users on that host
    └── user/         <username>.nix — specific user on every host
                      <username>-<hostname>.nix — specific user on one host

hosts/
├── snowfall/         desktop/KDE, AMD GPU, Prometheus+Grafana+Traefik+Cloudflare, distributed-builds
├── blizzard/         server, ZFS+NFS+Samba, MicroVM host, Tailscale subnet router, CrowdSec, k3s
├── avalanche/        desktop/GNOME, ThinkPad P51, nixos-hardware, iwlwifi patches
└── kaizer/           desktop/KDE, two users, NVIDIA, Java Temurin 8/17/21, per-user localization

vms/                  MicroVM definitions (one .nix per VM + infrastructure files)
lib/                  Nix helper functions (traefik, grafana, constants)
containers/           quadlet-nix Home Manager container modules
```

### Loader mechanics

```mermaid
flowchart TD
    SL["system-loader.nix\nlib.filesystem.listFilesRecursive ./modules"]
    HL["host-loader.nix\nlib.filesystem.listFilesRecursive ./hosts/\${hostname}"]
    HML["hm-loader.nix\nlib.filesystem.listFilesRecursive ./home\nexcluding /overrides/host/, /overrides/user/, /overrides/role/"]
    SL -->|"auto-imported\n(no manual imports needed)"| M1[modules/core/*]
    SL --> M2[modules/services/*]
    SL --> M3[modules/.../*]
    HL --> H1["hosts/<hostname>/hardware-configuration.nix"]
    HL --> H2["hosts/<hostname>/<hostname>.nix"]
    HL --> H3["hosts/<hostname>/packages.nix"]
    HML --> HM1[home/base.nix]
    HML --> HM2[home/programs/**]
    HML --> HM3[home/desktop/**]
    HML --> HM4[home/.../**]
```

The override files (`home/overrides/role/`, `home/overrides/host/`, and `home/overrides/user/`) are **not** auto-imported;
they are injected conditionally by `modules/core/home-users.nix` per user (role → host → user-wide → user@host). This is import order; Nix option priorities resolve overlapping definitions.

______________________________________________________________________

## 4. Option Namespaces

All custom options live under two top-level namespaces. Neither namespace collides with upstream
NixOS or Home Manager options.

```mermaid
flowchart LR
    subgraph "sys.* (NixOS system — modules/)"
        SR[sys.role\ndesktop / server]
        SU[sys.users.*]
        SH[sys.home.*]
        SEC[sys.secrets.*]
        SB[sys.boot\nlanzaboote / plymouth]
        SN[sys.networking\nbase / networkd / networkmanager]
        SP[sys.programs\ngaming / java / ssh / nix-ld / gnupg]
        SS[sys.services\n~60 service options]
        ST[sys.storage\nfilesystem mounts]
        SV[sys.virtualisation]
        SHRD[sys.hardware]
        SD[sys.desktop\nflavor enum]
        SNX[sys.nix]
        SOV[sys.overlays]
    end
    subgraph "hm.* (Home Manager — home/)"
        HL[hm.langs]
        HD[hm.desktop\ngnome / kde / hyprland / xdg]
        HPR[hm.programs\nbrowsers / development / terminal\nmedia / social / gaming\ngpg / tools / beets / fastfetch / gitea]
        HSV[hm.services\ngpgAgent / sshAgent]
        HSEC[hm.security.sops]
        HA[hm.accounts\nemail / calendar / contact]
        HF[hm.files]
    end
```

______________________________________________________________________

## 5. Role Architecture

Roles bundle opinionated defaults for a machine class. A host sets exactly one role (or neither).

```mermaid
flowchart TD
    RD["sys.role.desktop.enable = true\nrole-desktop.nix"]
    RS["sys.role.server.enable = true\nrole-server.nix"]

    RD --> RD1[sys.boot.lanzaboote.enable]
    RD --> RD2[sys.boot.plymouth.enable]
    RD --> RD3[sys.networking.base.enable]
    RD --> RD4[sys.networking.networkmanager.enable]
    RD --> RD5[sys.programs.gaming.enable\nsys.programs.java.enable\nsys.programs.ssh.enable]
    RD --> RD6[sys.services.openssh.enable\nsys.services.pipewire.enable\nsys.services.printing.enable\nsys.services.flatpak.enable\nsys.services.tailscale.enable]
    RD --> RD7[sys.virtualisation.enable]
    RD --> RD8[sys.home.enable]
    RD --> RD9["sys.services.autoUpgrade.enable = false"]

    RS --> RS1[sys.boot.lanzaboote.enable]
    RS --> RS2["sys.boot.plymouth — NOT enabled"]
    RS --> RS3[sys.networking.base.enable]
    RS --> RS4[sys.networking.networkd.enable]
    RS --> RS5[sys.programs.ssh.enable]
    RS --> RS6[sys.services.openssh.enable\nsys.services.tailscale.enable]
    RS --> RS7["sys.services.autoUpgrade.enable\ndates = monthly\nsshKeyPath = /root/.ssh/nix-config-deploy"]
    RS --> RS8[sys.home.enable]
    RS --> RS9["gaming / audio / flatpak / virtualisation — NOT enabled"]
```

Key differences between roles:

| Feature | Desktop | Server |
|---------|---------|--------|
| Plymouth boot splash | yes | no |
| Network stack | NetworkManager | systemd-networkd |
| Gaming + Steam | yes | no |
| Pipewire audio | yes | no |
| Flatpak | yes | no |
| Virtualisation (containers/VMs) | yes | no |
| Auto-upgrade | explicitly disabled | monthly |

______________________________________________________________________

## 6. Desktop Flavors

`sys.desktop.flavor` is an enum defined in `modules/desktop/base.nix`:

```
none | gnome | kde | hyprland | cosmic
```

Each value activates the matching `modules/desktop/flavors/<flavor>.nix` (display manager, DE
packages, system integration).

Home Manager auto-enablement applies **only** to `kde`, `gnome`, and `hyprland`. `cosmic` is
present in the enum but `hm.desktop.cosmic.enable` is **not** auto-set — it must be enabled
manually.

```mermaid
flowchart LR
    F["sys.desktop.flavor"]
    F -->|"kde"| KS[modules/desktop/flavors/kde.nix\nPlasma Login Manager + Plasma]
    F -->|"gnome"| GS[modules/desktop/flavors/gnome.nix\nGDM + GNOME]
    F -->|"hyprland"| HS[modules/desktop/flavors/hyprland.nix]
    F -->|"cosmic"| CS[modules/desktop/flavors/cosmic.nix\nno HM auto-enable]
    KS -->|"mkDefault"| KHM[hm.desktop.kde.enable = true]
    GS -->|"mkDefault"| GHM[hm.desktop.gnome.enable = true]
    HS -->|"mkDefault"| HHM[hm.desktop.hyprland.enable = true]
```

______________________________________________________________________

## 7. Home Manager Configuration

### Integration wiring

`modules/home-manager-integration.nix` sets global HM options:

- `useGlobalPkgs = true`, `useUserPackages = true`
- `backupFileExtension = "hm-backup-<timestamp>"`
- `sharedModules`: sops-nix HM, hyprland HM, quadlet-nix HM
- `extraSpecialArgs`: `inputs`, `VARS`, `hostName`

`modules/core/home-users.nix` discovers every `sys.users.<name>.enable = true` user and builds
a per-user Home Manager config from the import chain below, with `autoDesktopConfig` merged
separately via `lib.mkDefault`.

### Home Manager import and merge order (verified from `modules/core/home-users.nix`)

```mermaid
flowchart TD
    L1["1. hm-loader output\nauto-imported home/** modules\n(includes shared modules such as home/base.nix)"]
    L2["2. sys.home.extraModules\nhost-wide extra HM modules for all users"]
    L3["3. sys.home.template.imports\nhost-wide base template imports for all users"]
    L4["4. home/overrides/role/<role>.nix\n(if file exists and sys.role.<role>.enable = true)"]
    L5["5. home/overrides/host/<hostname>.nix\n(if file exists)"]
    L6["6. home/overrides/user/<username>.nix\n(if file exists)"]
    L7["7. home/overrides/user/<username>-<hostname>.nix\n(if file exists)"]
    L8["8. sys.home.users.<name>.extraModules\n+ sys.home.users.<name>.extraConfig.imports"]
    AD["autoDesktopConfig\nmerged separately with lib.mkDefault\nhm.desktop.<flavor>.enable\n(kde / gnome / hyprland only)"]
    L1 --> L2 --> L3 --> L4 --> L5 --> L6 --> L7 --> L8 --> OUT[Merged HM config for user]
    AD --> OUT
```

Import order does not itself determine which conflicting scalar option wins;
shared defaults use `lib.mkDefault` or an explicit `lib.mkOverride` priority.

`home/overrides/host/ssh-common.nix` is a shared SSH config fragment imported manually — it is
not named after a hostname and therefore bypasses the auto-override path.

### Home Manager option categories

| Category | Sub-keys |
|----------|----------|
| `hm.langs` | regional formatting locale |
| `hm.desktop` | gnome, kde, hyprland, xdg |
| `hm.programs` | browsers, development, terminal, media, social, gaming, gpg, tools, beets, fastfetch, gitea |
| `hm.services` | gpgAgent, sshAgent |
| `hm.security` | sops |
| `hm.accounts` | email, calendar, contact |
| `hm.files` | managed dotfiles |

Shared user packages are declared with `home.packages` in
[`home/packages.nix`](../home/packages.nix). Role, host, and per-user additions
use the same native option; see the
[package placement table](../home/README.md#package-placement).

______________________________________________________________________

## 8. Secrets Architecture

Secrets flow through three distinct layers so that consumer modules never touch SOPS primitives
directly.

```mermaid
flowchart TD
    NS["nix-secrets repo\nencrypted SOPS YAML\n(age, SSH host key)"]
    NS -->|"nix-secrets.secrets.secretsFile\n→ sops.defaultSopsFile"| SOPS

    SOPS["modules/core/sops.nix\nwhenEnabled condition {\n  path/to/secret = { owner = ...; };\n}\nEntries only created when service is enabled\n(hasTailscale, hasBorg, hasGrafana, …)"]

    SOPS -->|"sops-nix decrypts at activation\n→ /run/secrets/<path>"| PATH

    PATH["modules/security/secrets.nix\noptions.sys.secrets.* = nullOr str\n\nBridge in sops.nix:\nsys.secrets.tsKeyFile =\n  toString config.sops.secrets.\n  general/tsKeyFilePath .path;"]

    PATH -->|"config.sys.secrets.tsKeyFile\nconfig.sys.secrets.borgKeyFile\netc."| CON

    CON["Consumer modules\ne.g. tailscale.nix:48\nservices.tailscale.authKeyFile =\n  config.sys.secrets.tsKeyFile"]
```

The `whenEnabled` guard in `sops.nix` means no `sops.secrets` entry is created (and no `/run/secrets/`
path is expected at runtime) unless the corresponding service is actually enabled.

______________________________________________________________________

## 9. MicroVM Architecture

### Build pipeline

```mermaid
flowchart TD
    REG["vms/vm-registry.nix\nSingle source of truth\nCID · MAC · IP · prefix · port · mem · vCPU\ngateway · dns · tapId per VM"]
    BASE["vms/base.nix\nBaseline for all VMs:\n• standard kernel linuxPackages\n  (NOT hardened — explicit)\n• sysctl hardening\n• AppArmor\n• hardened openssh\n• immutable users, single admin\n• stateVersion = 24.11"]
    MK["vms/mkMicrovmConfig.nix\nTransforms registry attrs into NixOS module:\nmicrovm.hypervisor = cloud-hypervisor\nmicrovm.vsock.cid\nmicrovm.mem / vcpu\nmicrovm.interfaces / volumes\nnetworking + systemd.network\nAuto-appends /persist volume\nand /nix/store virtiofs share"]
    SVC["vms/<name>.nix\nPer-VM service module\n(actual application config)"]
    FM["vms/flake-microvms.nix\nmkMicrovm helper\nwraps each VM"]
    OUT["nixosConfigurations.*-vm\nvalidated against registry allocations"]

    REG --> MK
    BASE --> FM
    MK --> FM
    SVC --> FM
    FM --> OUT
```

Note: MicroVMs use `cloud-hypervisor` as the hypervisor. They do **not** use `system-loader.nix`
and therefore do not inherit host-only modules.

### Host-side lifecycle, network policy, and public HTTP publication

The physical host manages instances through
`sys.virtualisation.microvm.instances.<name>`. Enabling an instance starts the
VM but never publishes it. Standard public HTTP publication is a separate,
instance-local intent containing one hostname label and one named compatibility
policy.

`modules/virtualisation/microvm-base.nix` combines that intent with the
canonical public domain, the registry-owned VM IP and primary port, and the
host's compatibility-policy mapping. It validates the complete publication,
then renders Cloudflare Tunnel ingress and the matching Traefik router/service
together. CrowdSec is mandatory, and the built-in strict security policy cannot
be overridden.

Raw port forwarding remains a separate transport concern. Host services and
bespoke multi-host or path routes, including Matrix discovery, remain explicit
in the host Cloudflare and Traefik configuration. See the canonical
[publication diagram and configuration example](../vms/README.md#host-side-enablement)
and [ADR 0001](adr/0001-model-public-http-publication-as-instance-intent.md).

The same module derives every enabled instance's tap, bridge, MAC, IP, static
FDB entry, and static neighbor from the VM registry. A host-owned native
nftables `bridge` table validates that identity and permits only declared,
directional service edges plus registry-derived WireGuard client paths. A
separate `inet` table blocks same-bridge and cross-MicroVM-bridge host routing.
This policy is independent of the standard NixOS firewall and NAT backend.
Blizzard is configured explicitly for `enforce`; the preceding audit window
and approval are recorded in the dated deployment report. `audit` remains the
declarative rollback mode. See the [network policy reference](../vms/README.md#host-side-network-policy)
and [ADR 0002](adr/0002-enforce-host-owned-microvm-network-policy.md).

### VM inventory

| VM | IP | Port | RAM | vCPU | Notes |
|----|-----|------|-----|------|-------|
| adguard | 10.100.0.10 | 11010 | 3 GB | 1 | DNS sinkhole |
| wireguard | 10.100.0.11 | 56943 | 512 MB | 1 | VPN gateway |
| searx | 10.100.0.12 | 11012 | 2 GB | 1 | Meta-search |
| prowlarr | 10.100.0.20 | 11020 | 1 GB | 1 | Indexer aggregator |
| sonarr | 10.100.0.21 | 11021 | 1 GB | 1 | TV PVR |
| radarr | 10.100.0.22 | 11022 | 1 GB | 1 | Movie PVR |
| bazarr | 10.100.0.23 | 11023 | 1 GB | 1 | Subtitles |
| readarr | 10.100.0.24 | 11024 | 1 GB | 1 | Books PVR |
| lidarr | 10.100.0.26 | 11028 | 1 GB | 1 | Music PVR |
| qbittorrent | 10.100.0.30 | 11030 | 2 GB | 1 | Torrent — WG-routed |
| sabnzbd | 10.100.0.31 | 11031 | 1 GB | 1 | Usenet — WG-routed |
| overseerr | 10.100.0.40 | 11040 | 1 GB | 1 | Seerr media requests (legacy VM name; [migration](seerr.md)) |
| ombi | 10.100.0.41 | 11041 | 1 GB | 1 | Media requests (legacy) |
| tautulli | 10.100.0.42 | 11042 | 1 GB | 1 | Plex stats |
| actual | 10.100.0.51 | 11051 | 1 GB | 1 | Actual Budget |
| firefox | 10.100.0.52 | 11052 | 4 GB | 4 | Browser VM — WG-routed |
| brave | 10.100.0.54 | 11054 | 4 GB | 4 | Browser VM — WG-routed |
| gitea | 10.100.0.50 | 11050 | 2 GB | 2 | Git forge |
| matrix-synapse | 10.100.0.60 | 11060 | 4 GB | 4 | Matrix homeserver |
| paperless | 10.100.0.61 | 11061 | 8 GB | 4 | Document management |
| firefly | 10.100.0.62 | 11062 | 2 GB | 2 | Personal finance |
| firefly-importer | 10.100.0.63 | 11063 | 512 MB | 1 | Firefly data import |
| immich | 10.100.0.70 | 11070 | 8 GB | 4 | Photo library |
| mealie | 10.100.0.71 | 11071 | 1 GB | 1 | Meal planning |
| trigger | 10.100.0.80 | 11080 | 12 GB | 6 | Workflow automation |
| pocket-id | 10.100.1.2 | 11081 | 1 GB | 1 | Passkey-based OIDC provider |

______________________________________________________________________

## 10. Network Topology

All MicroVMs except Pocket ID are configured on the shared `10.100.0.0/24`
subnet bridged to the `blizzard` host. qBittorrent, SABnzbd, Firefox, and Brave
use the WireGuard VM as their configured gateway; Brave is currently disabled.
Pocket ID is the sole guest on `pocket-id-br0`, a dedicated
`10.100.1.0/30` host-to-VM segment.

The host-owned network policy installs non-aging static registry FDB entries
and permanent neighbors, disables unknown-unicast and multicast flooding,
authenticates Ethernet/ARP identities and ordinary-VM IPv4 sources, and filters
lateral traffic through explicit service and WireGuard edges. The WireGuard
gateway intentionally may originate traffic for its derived VPN clients. Its
native nftables `inet` table blocks host-routed
traffic both within `microvm-br0` and between `microvm-br0` and
`pocket-id-br0`; Pocket ID's firewall additionally accepts TCP ports `22` and
`11081` only from Blizzard's `10.100.1.1/32` source. Peer MicroVMs therefore
cannot route around the dedicated Layer-2 boundary or bypass Traefik and
CrowdSec.

```mermaid
flowchart TD
    HOST["blizzard host\n192.168.2.x\n10.100.0.1 + 10.100.1.1"]
    ADG["adguard-vm\n10.100.0.10\nDNS sinkhole"]
    WG["wireguard-vm\n10.100.0.11\nVPN gateway"]
    REST["Other VMs\nselected 10.100.0.12–71 addresses + 10.100.0.80\ndefault gateway = 10.100.0.1"]
    PIDBR["pocket-id-br0\n10.100.1.0/30\ndedicated L2 + host L3 filter"]
    PID["pocket-id-vm\n10.100.1.2"]

    HOST --> ADG
    HOST --> WG
    HOST --> REST
    HOST --> PIDBR
    PIDBR --> PID

    QB["qbittorrent-vm\n10.100.0.30"]
    SAB["sabnzbd-vm\n10.100.0.31"]
    FF["firefox-vm\n10.100.0.52"]
    BR["brave-vm\n10.100.0.54"]

    WG -->|"default route for\nWG-routed VMs"| QB
    WG --> SAB
    WG --> FF
    WG --> BR

    ADG -->|"DNS for WG-routed VMs\ndns = 10.100.0.11"| QB
    ADG --> SAB

    TS["Tailscale subnet router\nblizzard advertises\n192.168.2.0/24 + 10.100.0.0/24"]
    HOST --> TS
```

WG-routed VMs (qbittorrent, sabnzbd, firefox, brave) set `gateway = 10.100.0.11` in the
vm-registry. qbittorrent and sabnzbd also use `dns = 10.100.0.11` (wireguard-vm).
For each enabled registry relationship, the host makes the client MicroVM unit
require and start after the gateway unit. Systemd reverses that ordering during
shutdown, so enabled clients stop before the gateway. Inside `wireguard-vm`,
the firewall remains active until after `wg-quick-wg0` stops and owns both the
local OUTPUT and forwarded-traffic kill switches. The gateway uses fwmark
`51820` and an explicit conntrack ceiling of 32,768 entries.
The dedicated `10.100.1.0/30` identity segment is not advertised through
Tailscale. Host forwarding filters keep the shared VM segment from reaching
it, and Pocket ID accepts administrative SSH and Traefik backend traffic only
when it originates from Blizzard's dedicated-bridge address.

______________________________________________________________________

## 11. Library Helpers

| File | Exports | Purpose |
|------|---------|---------|
| `lib/constants.nix` | Tailscale endpoints, namespaced host/VM/secondary/network ports, and monitoring identifiers | Loaded once as `consts` in `flake.nix`; the same value is passed to NixOS, VM, and Home Manager modules |
| `lib/traefik.nix` | `mkSecurityHeaders`, `mkRoutes`, `mkReverseProxyOptions`, `mkTraefikDynamicConfig`, `mkCfTunnelAssertion`, `defaultPermissionsPolicy`, `defaultCsp` | Generates shared headers and host-service or bespoke route config; standard MicroVM publication is rendered by `microvm-base.nix` |
| `lib/grafana-dashboards.nix` | `fetchGrafanaDashboard`, `community.*`, `custom.*`, `all` | Fetches Grafana.com dashboards by ID; bundles community (node-exporter-full, kubernetes-cluster) and custom (arr-services, cloudflare-overview, zfs-overview, power-consumption, ups-monitoring, electricity-prices) sets |
| `lib/grafana.nix` | `prometheusDatasource`, `mkRow`, `mkGauge`, `mkStat`, `mkTimeseries`, `mkBargauge`, `mkTarget`, `mkDashboard`, default field configs | Nix-native Grafana panel/dashboard builders |

See `lib/README.md` for the full API reference.

______________________________________________________________________

## 12. Host Reference

| Host | Role | Desktop | Key features |
|------|------|---------|--------------|
| `snowfall` | desktop | KDE | AMD GPU, openrazer, distributed-builds server, Prometheus + Grafana + Traefik + Cloudflare tunnel |
| `blizzard` | server | none | ZFS + NFS + Samba, full monitoring stack, MicroVM host, Tailscale subnet router (192.168.2.0/24 + 10.100.0.0/24), CrowdSec |
| `avalanche` | desktop | GNOME | ThinkPad P51, nixos-hardware, iwlwifi BT coexistence patches |
| `kaizer` | desktop | KDE | Two users (gianluca + luke; frankie disabled), lanzaboote **disabled**, NVIDIA, Java Temurin 8/17/21, per-user localization |

### Host file pattern

Every `.nix` file under `hosts/<hostname>/` is auto-imported by `host-loader.nix` — no explicit
`imports` list needed for files local to the host directory.

```nix
# hosts/<hostname>/<hostname>.nix
{ lib, ... }: {
  networking = {
    hostName = lib.mkForce "<hostname>";
    hostId   = lib.mkForce "<8-char-hex>";
  };

  sys = {
    role.server.enable = true;   # or role.desktop.enable
    users.zeno.enable  = true;

    services.tailscale.enable = true;
  };
}
```

______________________________________________________________________

## 13. Security Architecture

### Secure Boot (lanzaboote)

- `modules/boot/secureboot.nix`: `sys.boot.lanzaboote.enable` sets `boot.lanzaboote.enable = true`
  with `pkiBundle = "/etc/secureboot"`.
- Both roles enable it by default. `sbctl` is added to system packages.
- Exception: `kaizer` explicitly disables lanzaboote.

### Secrets (sops-nix)

- Encrypted with age, using the SSH host key (`/etc/ssh/ssh_host_ed25519_key`) as the age identity.
- `sops.secrets` entries are created conditionally — only when the consuming service is enabled
  (see §8). No dangling secret paths at runtime.
- Consumer modules read `config.sys.secrets.*` path strings; they never reference `sops.secrets`
  directly.
- Home Manager has a separate user-runtime layer. `home/security/sops.nix`
  maps `hm.security.sops.*` into the Home Manager SOPS-Nix module, which uses
  `%r/secrets.d` for generations and `%r/secrets` for stable user symlinks.
- The opt-in `hm.programs.gitea` module declares the private
  `gitea/cf_access_id` and `gitea/cf_access_secret` keys, renders the
  `$XDG_CONFIG_HOME/sops-nix/secrets/rendered/gitea-git-http` include with mode
  `0400`, and keeps the helper/template scoped to zeno on snowfall. It requires
  user SOPS and Git to remain enabled.

### Sandfly targets

- `modules/security/sandfly-target.nix` defines the policy-gated
  `sys.security.sandflyTarget.*` interface for agentless scans through dedicated
  OpenSSH listeners on TCP 2222 over Tailscale, with per-host scanner keys and
  an early firewall guard restricted to the scanner's exact source address.
- The `sandfly` account is root-equivalent through unrestricted passwordless
  sudo. Snowfall and Blizzard declare the target enabled and
  `tailscalePolicyReady = true`; this operator assertion does not verify the
  live policy. Human Tailscale SSH must independently deny `sandfly` and `root`,
  including through broader additive rules.
- [The Sandfly operations runbook](sandfly.md) owns policy setup, enablement,
  verification, and rollback.

### MicroVM hardening

- **Kernel**: `pkgs.linuxPackages` — standard (NOT hardened). Hardening is applied via sysctl, not
  kernel variant.
- **sysctl**: kernel hardening flags set in `vms/base.nix`.
- **AppArmor**: enabled on all VMs.
- **Kernel modules**: bluetooth, uvcvideo (and others) blacklisted.
- **SSH**: hardened openssh config, `PermitRootLogin = no`, keys only.
- **Users**: immutable, single `admin` user per VM.
- **Host network boundary**: registry-derived FDB/neighbors and native nftables
  bridge/inet policy reject identity spoofing, unknown taps, undeclared lateral
  traffic, and host-routed bridge bypasses.
- **VPN gateway boundary**: registry-derived service ordering, a stable fwmark,
  persistent local/forwarding kill switches, and a measured conntrack ceiling
  keep WireGuard clients fail-closed across tunnel and host shutdowns.

### Auto-upgrade

- `modules/services/auto-upgrade.nix` (`sys.services.autoUpgrade`).
- Server role: `dates = "monthly"`, uses a dedicated deploy SSH key at `/root/.ssh/nix-config-deploy`.
- Desktop role: explicitly disabled (`enable = false`).

### Disko (disk management)

- Disko is included in `mkHost` and is active for Avalanche through
  `hosts/avalanche/disko.nix`.
- Avalanche's layout uses a GPT/EFI disk with Btrfs subvolumes for the system,
  home, Nix store, state, logs, temporary files, and snapshots, plus a
  dedicated swapfile subvolume.
- Avalanche's generated `hardware-configuration.nix` does not declare the
  local root, boot, or swap devices; Disko owns those physical-disk
  declarations.
- The layout is destructive when run in `destroy,format,mount` mode. Verify the
  physical disk and replace the default `/dev/nvme0n1` with its stable
  `/dev/disk/by-id/...` path before installation.

______________________________________________________________________

## 14. Build and Validation

### Commands

| Task | Command |
|------|---------|
| Format all files | `nix fmt` |
| Run all flake checks locally | `nix flake check` |
| Check with trace on failure | `nix flake check --show-trace` |
| Evaluate all flake outputs without building | `nix flake check --no-build` |
| Run only the Cloudflare metrics tests | `nix build .#checks.x86_64-linux.cloudflare-metrics --no-link --print-build-logs` |
| Run only the Matrix baseline tests | `nix build .#checks.x86_64-linux.matrix-baseline --no-link --print-build-logs` |
| Run only the Matrix–WhatsApp bridge tests | `nix build .#checks.x86_64-linux.matrix-whatsapp-bridge --no-link --print-build-logs` |
| Run only the MicroVM publication tests | `nix build .#checks.x86_64-linux.microvm-publication --no-link --print-build-logs` |
| Run only the blackbox observability tests | `nix build .#checks.x86_64-linux.blackbox-observability --no-link --print-build-logs` |
| Run only the MicroVM network-policy test | `nix build .#checks.x86_64-linux.microvm-network-policy --no-link --print-build-logs` |
| Run only the Sandfly target tests | `nix build .#checks.x86_64-linux.sandfly-target --no-link --print-build-logs` |
| Run only the Scrutiny service tests | `nix build .#checks.x86_64-linux.scrutiny --no-link --print-build-logs` |
| Run only the user accounts tests | `nix build .#checks.x86_64-linux.user-accounts --no-link --print-build-logs` |
| Run only the VictoriaMetrics contract tests | `nix build .#checks.x86_64-linux.victoriametrics --no-link --print-build-logs` |
| Build without switching | `nix build .#nixosConfigurations.<host>.config.system.build.toplevel` |
| Apply to current host | `sudo nixos-rebuild switch --flake .#<hostname>` |
| Test without switching | `sudo nixos-rebuild test --flake .#<hostname>` |
| Dry run (show what changes) | `nixos-rebuild dry-run --flake .#<hostname>` |

The `flake-check.yml` workflow uses `.github/scripts/flake_ci.py` to
select checks for ordinary PR changes. Mapped changes evaluate their selected
dependencies. Shared or unknown runtime inputs and merge requests select full
validation. Choose **Re-run all jobs** to run the classifier again and force
full validation. Both gates reject a full plan from a previous attempt.
Retrying only a worker on an affected-only plan will
leave both required checks absent. Forks do not run private workers.
Full runs use five independent runners for output evaluation, deployment
checks, runtime checks, remaining checks with CrowdSec fixtures, and
`microvm-lifecycle`. Each build worker runs its checks sequentially.
Pushes to main, manual runs and nightly runs also trigger full validation.
It evaluates host toplevels, deployment profile paths, the formatter, checks and
development shells. It builds every declared check.
Only full validation on a same-repository PR publishes
`flake-check` and `full-suite`. Queued requests can reuse both successful
gates for the same PR, head and base.
See [Conditional Flake Check](reference-ci.md#conditional-flake-check)
for the dependency map and coverage limits. Host and Home Manager evaluations
run separately in `validate-config.yml`.

Hosts: `snowfall`, `blizzard`, `avalanche`, `kaizer`.

### Formatter chain (`nix fmt`)

treefmt-nix orchestrates the following formatters in one pass:

| Formatter | Targets |
|-----------|---------|
| `nixfmt` | `*.nix` |
| `shfmt` | shell scripts (2-space indent) |
| `yamlfmt` | `*.yaml`, `*.yml` |
| `mdformat` | `*.md` |
| `jsonfmt` | `*.json` |
| `ruff` | `*.py` |

Excluded paths: `.github/workflows/`, `*.lock`, `result*`, `.direnv/`.

### Dev shell

`devShells.x86_64-linux.default` provides: `nil`, `nixfmt`, `deadnix`, `statix`, `sops`,
`ssh-to-age`.

______________________________________________________________________

## 15. Extension Patterns

### Add a system module

1. Create `modules/<category>/<name>.nix`.
1. Define `options.sys.<category>.<name>.enable = lib.mkEnableOption "...";` (and any other options).
1. Implement `config = lib.mkIf cfg.enable { ... };`.
1. Done — `system-loader.nix` picks it up automatically.

### Add a Home Manager module

1. Create `home/<category>/<name>.nix`.
1. Define `options.hm.<category>.<name>.enable = lib.mkEnableOption "...";`.
1. Implement `config = lib.mkIf cfg.enable { ... };`.
1. Done — `hm-loader.nix` picks it up automatically.

### Add a new host

1. Create `hosts/<hostname>/`.
1. Add `hardware-configuration.nix` (from `nixos-generate-config`).
1. Add `<hostname>.nix` with `sys.role.*`, user enables, and any service toggles.
1. Optionally add `packages.nix` for host-specific packages.
1. Add the hostname to `lib/physical-hosts.json`; the flake and CI share this inventory.

### Add a user

1. Add the user to `nix-secrets` (`VARS.users.<username>`).
1. Enable per-host: `sys.users.<username>.enable = true;` in the host file.
1. Optionally add `home/overrides/user/<username>.nix` for cross-host HM defaults.
1. Optionally add `home/overrides/user/<username>-<hostname>.nix` for host-specific HM tweaks.

### Add a service VM

1. Add or reuse the service port in `lib/constants.nix` under the appropriate
   `ports.*` namespace (`ports.vm` for a MicroVM primary service).
1. Add an entry to `vms/vm-registry.nix` (CID, MAC, IP, port, mem, vcpu, gateway).
1. Create `vms/<name>.nix` with the service NixOS config.
1. Register the VM in `vms/flake-microvms.nix`.
1. If the VM needs secrets, add a `whenEnabled has<Name>` block in `modules/core/sops.nix`.

### Add host-wide HM overrides

1. Create `home/overrides/host/<hostname>.nix`.
1. Any `hm.*` options set there apply to every user on that host.
1. Use `lib.mkForce` when you need to override a higher-priority option definition.

______________________________________________________________________

*Last verified against source: 2026-04-27*
