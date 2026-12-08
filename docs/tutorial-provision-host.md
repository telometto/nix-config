# Tutorial: Provision a New Host

This tutorial assumes NixOS is already installed. Disaster recovery, retained
data and recovery identity requirements are tracked separately in the
[R-14 persistence/recovery design](persistence-recovery-design.md); that design
is not an implemented installer or approved disk plan.

Goal: Bring a new machine under this repo, with auto-loaded system and Home Manager modules, a desktop flavor (optional), and enabled users from `VARS`.

## Provisioning Flow

```mermaid
sequenceDiagram
    participant M as Target Machine
    participant R as Repo
    participant S as nix-secrets

    M->>R: git clone
    M->>M: nixos-generate-config (hardware-configuration.nix)
    R->>R: create hosts/<hostname>/
    R->>R: register in lib/physical-hosts.json
    M->>S: configure SOPS age key
    M->>M: nixos-rebuild switch --flake .#<hostname>
    M-->>M: system built, users created, HM active
```

## Prerequisites

- NixOS installed on the target machine.
- SSH access to this repo (`github.com/telometto/nix-config`).
- SSH access to the private `nix-secrets` repo (provides `VARS`).

## Step 1: Clone the Repo

```bash
git clone https://github.com/telometto/nix-config.git
cd nix-config
```

## Step 2: Generate Hardware Config

Run on the target machine and place the output in the new host directory:

```bash
mkdir -p hosts/<hostname>
nixos-generate-config --show-hardware-config > hosts/<hostname>/hardware-configuration.nix
```

For a host whose storage is managed by Disko, use `--no-filesystems` instead
and keep the `disko.nix` layout as the source of truth:

```bash
nixos-generate-config --no-filesystems --show-hardware-config > hosts/<hostname>/hardware-configuration.nix
```

Before using a destructive layout, identify the target disk and prefer its
stable by-id path:

```bash
ls -l /dev/disk/by-id/ | grep -i nvme
```

Disko's `destroy,format,mount` mode erases the selected disk. Review the
resolved device and layout immediately before running it.

## Step 3: Create Host Directory

Create `hosts/<hostname>/` and populate it with at minimum:

- `hardware-configuration.nix` — generated above
- `packages.nix` — optional per-host package list
- `<hostname>.nix` — role, desktop flavor, and user toggles

Example `<hostname>.nix`:

```nix
{ lib, ... }:
{
  networking.hostName = lib.mkForce "<hostname>";

  sys.role.desktop.enable = true;      # or sys.role.server.enable
  sys.desktop.flavor = "gnome";       # none | kde | gnome | cosmic | hyprland; `none` is the default for servers/headless installs

  sys.users.zeno.enable = true;
}
```

All `.nix` files in the host directory (including `hardware-configuration.nix`
and `packages.nix`) are auto-imported by
[host-loader.nix](../host-loader.nix) — no explicit `imports` needed for local
files.

## Step 4: Configure SOPS

Any service that uses secrets (Tailscale, borgbackup, etc.) requires the
host's age key to be registered in `.sops.yaml` before secrets will decrypt.

Follow [SOPS Setup Guide](sops-setup-guide.md) to derive the host's age
recipient, update the private `nix-secrets` repository, and re-encrypt the
affected secret files. Until that guide is complete for the host, any
secrets-enabled service can fail with a SOPS decryption error.

## Step 5: Register in the physical-host inventory

Add the hostname to [`lib/physical-hosts.json`](../lib/physical-hosts.json).
The flake uses that inventory to construct each physical host with `mkHost`;
CI reads the same list without evaluating private inputs. Use a unique,
lowercase DNS label of 1–63 characters, then validate the inventory:

```bash
python3 -B .github/scripts/discover_hosts.py
```

## Step 6: Build and Switch

```bash
sudo nixos-rebuild switch --flake .#<hostname>
```

This builds the system with all modules auto-imported and sets up Home Manager
for enabled users.

## Verify

- Desktop flavor applies (if enabled): KDE/GNOME/Hyprland HM bits auto-enable.
- Users exist and can log in; HM profiles are active.
- Services enabled via `sys.services.*` are running:
  ```bash
  systemctl status tailscaled   # example
  journalctl -u <service> -n 50
  ```
- Check that secrets decrypted correctly — no `sops` errors in the journal.

## Next Steps

- Add host-wide HM overrides: `home/overrides/host/<hostname>.nix`
- Add cross-host user overrides: `home/overrides/user/<user>.nix`
- Add user@host overrides: `home/overrides/user/<user>-<hostname>.nix`
- Enable additional services via `sys.services.*` in the host file or
  dedicated files under `hosts/<hostname>/`
