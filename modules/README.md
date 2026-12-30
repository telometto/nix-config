## System Modules

Auto-loaded NixOS modules providing configurable system components via the
`sys.*` option namespace.

### How It Works

All `.nix` files under `modules/` are automatically imported by
[system-loader.nix](../system-loader.nix). No manual registration required —
create a module and it becomes available immediately.

### Module pattern

Every module follows the same structure:

```nix
{ lib, config, ... }:
let cfg = config.sys.<category>.<name>; in
{
  options.sys.<category>.<name>.enable = lib.mkEnableOption "...";
  config = lib.mkIf cfg.enable { ... };
}
```

Additional typed options (port, data directory, secret references, etc.) sit
alongside the mandatory `enable` flag.

______________________________________________________________________

### Directory structure

| Directory | What lives there | Example options |
|-----------|-----------------|-----------------|
| [boot/](boot/) | Plymouth splash (`sys.boot.plymouth.*`), Lanzaboote / Secure Boot (`sys.boot.lanzaboote.*`) | `sys.boot.plymouth.enable`, `sys.boot.lanzaboote.enable` |
| [core/](core/) | Cross-cutting essentials: roles, users, Home Manager integration, sops, overlays, distributed builds, nixpkgs settings, locale, packages | `sys.users.*`, `sys.home.*`, `sys.nix.*` |
| [desktop/](desktop/) | `base.nix` declares `sys.desktop.flavor` enum; `flavors/{gnome,kde,hyprland,cosmic}.nix` implement each flavour | `sys.desktop.flavor` |
| [hardware/](hardware/) | NVIDIA drivers and [YubiKey support](../docs/how-to-yubikey.md) | `sys.hardware.nvidia.enable`, `sys.hardware.yubikey.enable` |
| [networking/](networking/) | `base.nix`, `networkd.nix`, `networkmanager.nix` | `sys.networking.networkd.enable`, `sys.networking.networkmanager.enable` |
| [programs/](programs/) | System-wide programs: ssh, gaming, java, gnupg, jellyfin-gpu, nix-ld, python-venv, mtr | `sys.programs.gaming.enable` |
| [security/](security/) | Secret-path declarations, TPM-backed KWallet unlocking, OpenSSH hardening, dedicated Sandfly scan listeners/accounts, disabled execution metadata collection, and disabled host ingress guards | `sys.secrets.*`, `sys.security.kwalletTpm.*`, `sys.security.sandflyTarget.*`, `sys.security.executionAudit.*`, `sys.security.hostIngress.*` |
| [services/](services/) | ~60 service modules — see [services/README.md](services/README.md) for the full catalog | `sys.services.grafana.enable`, `sys.services.traefik.enable` |
| [storage/](storage/) | `filesystems.nix` **only** (`sys.storage.filesystems.*`) — ZFS, NFS, and sanoid live in `services/` | `sys.storage.filesystems.*` |
| [virtualisation/](virtualisation/) | `virtualisation.nix`, `microvm-base.nix` (`sys.virtualisation.*`), `libvirtd.nix`, `k3s.nix` | `sys.virtualisation.enable` |

Top-level files (not in a subdirectory):

| File | Purpose |
|------|---------|
| [role-desktop.nix](role-desktop.nix) | Bundles desktop defaults: Secure Boot, Plymouth, gaming, Flatpak, Pipewire, Tailscale, Home Manager |
| [role-server.nix](role-server.nix) | Bundles server defaults: Secure Boot, networkd, auto-upgrade, Tailscale, Home Manager |
| [home-manager-integration.nix](home-manager-integration.nix) | Wires Home Manager into the NixOS module system at the system level |

______________________________________________________________________

### Roles

Enable a role in your host configuration:

```nix
sys.role.desktop.enable = true;
# or
sys.role.server.enable = true;
```

`role-desktop.nix` enables: Secure Boot, Plymouth, gaming, Flatpak, Pipewire,
Tailscale, Home Manager.

`role-server.nix` enables: Secure Boot, networkd, auto-upgrade, Tailscale,
Home Manager.

Routine role preferences use `lib.mkDefault`: desktop Plymouth enable/theme,
Java, gaming/Steam, PipeWire, printing, Flatpak, and virtualization, plus server
Plymouth enable. Hosts can override them with ordinary assignments:

```nix
sys.services.printing.enable = false;
```

Package, theme-package, and overlay lists remain additive. Secure Boot,
firewall, networking, SSH/Tailscale, GnuPG, maintenance/upgrades, Home Manager
integration, and QMK device-access settings retain their existing priorities.
Overriding those settings still requires an explicit priority where the role
defines a conflicting value.

Role-wide system package lists can be declared directly inside the role's
conditional configuration. The desktop role installs `asdf-vm` for laptops
and desktops. `modules/core/packages.nix` supplies common system packages;
`hosts/<hostname>/packages.nix` adds host-specific packages. See the
[package placement table](../home/README.md#package-placement) for the
corresponding Home Manager scopes.

______________________________________________________________________

### Adding a new module

1. Create `modules/<category>/<name>.nix`.
1. Define options under `options.sys.<category>.<name>.*`.
1. Implement `config = lib.mkIf cfg.enable { ... };`.
1. Done — the module auto-loads, no registration needed.

______________________________________________________________________

### KDE login

The KDE flavor uses Plasma Login Manager on Wayland. NixOS supplies the
Plasma session and honors `services.displayManager.autoLogin` per host.
On first setup, KWin starts with Num Lock enabled at the greeter. Existing
greeter keyboard settings take precedence.

To return to SDDM, set `services.displayManager.sddm.enable = true;` on the
host. This disables the Plasma Login default and enables the Pixel Sakura
theme, its Qt dependencies and fonts. To use SDDM without the theme, set
`sys.desktop.sddmTheme.enable = false;` as well. Both managers support
[TPM-backed KWallet unlocking](../docs/kwallet-tpm.md).

### Libvirt GUI snapshots

`sys.virtualisation.libvirtd.enable` provides preferred QCOW2 UEFI firmware
and NVRAM templates for new x86 VMs. Create VMs normally in virt-manager with
UEFI firmware and QCOW2 disks; no declarative per-VM configuration is required.
The templates preserve QEMU's upstream machine matching and Secure Boot features.
Firmware paths under `/etc/qemu/firmware-images/` avoid Nix store-hash changes.
Upstream image basenames can still change; the alias does not pin firmware versions.

Existing VMs retain their recorded firmware and NVRAM configuration. VMs with
RAW NVRAM still require a [one-time migration](../docs/libvirt-firmware.md)
before internal snapshots work. The runbook includes rollback and runtime
acceptance checks; the build-level `libvirt-firmware` check validates artifacts.
Other devices, such as passthrough devices, may impose snapshot restrictions.

### Related documentation

- [Host access audit](../docs/host-access-audit.md) — Disabled authentication,
  privilege and targeted security-file metadata with independent preservation

- [Google Drive in KDE](../docs/how-to-google-drive.md) — System-wide account
  packages and Snowfall's private Google Drive OAuth provider

- [services/README.md](services/README.md) — Full service catalog

- [vms/README.md](../vms/README.md) — MicroVM inventory and network topology

- [Architecture notes](../CLAUDE.md) — High-level repo architecture

See [TPM-backed KWallet unlocking](../docs/kwallet-tpm.md) for the opt-in module,
local enrollment, boot-update behavior and recovery.
