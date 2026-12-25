## NixOS Configuration

Modular NixOS flake with automatic module loading for multiple hosts.

## Quick Start

```bash
git clone --depth=1 https://github.com/telometto/nix-config.git
cd nix-config
sudo nixos-rebuild switch --flake .#<hostname>
```

## Features

- **Auto-loaded modules** — Drop files in [modules/](modules/) or [home/](home/)
  and they're automatically imported
- **Role-based defaults** — Enable `sys.role.desktop` or `sys.role.server` for
  sensible defaults
- **Per-host toggles** — Enable users and services per machine with `sys.*`
  options

## Loader Fan-out

```mermaid
flowchart LR
    F["flake.nix\nmkHost(hostname)"] --> SL["system-loader.nix\nmodules/**/*.nix"]
    F --> HL["host-loader.nix\nhosts/hostname/**/*.nix"]
    F --> HM["home-manager nixosModule"]
    HM --> HML["hm-loader.nix\nhome/**/*.nix\n(excl. overrides/)"]
    HM --> OV["home/overrides/\nhost/ + user/\n(explicit, conditional)"]
```

## Repository Structure

| Directory | Purpose |
|-----------|---------|
| [modules/](modules/) | System modules (`sys.*` options) — auto-loaded |
| [home/](home/) | Home Manager modules (`hm.*` options) — auto-loaded |
| [hosts/](hosts/) | Host configurations — auto-loaded per host |
| [vms/](vms/) | MicroVM definitions and current inventory |
| [containers/](containers/) | Rootless Podman containers (Home Manager modules) |
| [lib/](lib/) | Shared helpers (Traefik, Grafana, constants) |
| [dashboards/](dashboards/) | Grafana dashboard JSON files |
| [docs/](docs/) | Documentation |

## Host Configuration

```nix
# hosts/<hostname>/<hostname>.nix
{
  sys.role.desktop.enable = true;      # or sys.role.server.enable
  sys.desktop.flavor = "kde";          # gnome, kde, hyprland
  sys.users.zeno.enable = true;        # enable users per host
  sys.services.tailscale.enable = true;
}
```

## Hosts

| Host | Role | Desktop | Description |
|------|------|---------|-------------|
| snowfall | Desktop | KDE | Primary workstation; AMD GPU, distributed builds, monitoring stack |
| blizzard | Server | — | Home server; ZFS, NFS, MicroVM host, Tailscale subnet router |
| avalanche | Desktop | GNOME | ThinkPad P51; nixos-hardware module, iwlwifi+BT workaround |
| kaizer | Desktop | KDE | External access; NVIDIA GPU, multi-user (gianluca+frankie), Java |

## Package Selection

Use `environment.systemPackages` for system-wide packages and `home.packages`
for user profiles. Lists add together across the existing role, host, and user
files. Desktop/laptop packages such as `asdf-vm` belong in
`modules/role-desktop.nix`; host-specific additions stay in
`hosts/<hostname>/packages.nix`. See the full
[package placement table](home/README.md#package-placement) for common,
role-wide, host-wide, and per-user Home Manager packages.

## Common Commands

Full evaluation commands require SSH access to the private `nix-secrets` flake.
If that key is unavailable, use CI as the source of truth and see
[Reference: CI](docs/reference-ci.md#introduction).

| Command | Description |
|---------|-------------|
| `sudo nixos-rebuild switch --flake .#<host>` | Apply configuration |
| `nix build .#nixosConfigurations.<host>.config.system.build.toplevel` | Build only |
| `nix fmt` | Format repository |
| `nix flake check` | Run checks |

## Lockfile Maintenance

- Incremental lock updates run automatically every 3 hours via
  `.github/workflows/update-nix-lock.yml`. The workflow waits for `flake-check`,
  `full-suite` and the full `Configuration Validation` host matrix to pass
  before enabling auto-merge. The updater also checks the latest Copilot
  review on that revision. If the review was dismissed or has inline comments,
  the updater skips the request. Dismissing a review does not cancel an
  existing auto-merge request.
- Full lock recreation runs monthly (and manually) via
  `.github/workflows/update-nix-lock-recreate.yml` using
  `nix flake update --recreate-lock-file`. On creation or update, the workflow
  checks the latest Copilot review and PR head before requesting auto-merge.
  Branch protection enforces required checks.

## Documentation

| Document | Description |
|----------|-------------|
| [Tutorial: Provision Host](docs/tutorial-provision-host.md) | Set up a new machine |
| [How-To: Add Hosts and Users](docs/how-to-add-host-and-users.md) | Add new hosts/users |
| [Reference: Architecture](docs/reference-architecture.md) | Options and stack quick reference |
| [Reference: CI](docs/reference-ci.md) | CI workflows reference |
| [SOPS Setup Guide](docs/sops-setup-guide.md) | Host recipient setup and secret flow |
| [Credential Lifecycle](docs/credential-lifecycle.md) | Password, SSH key, and service secret rotation policy |
| [Project Roadmap](docs/roadmap.md) | Curated implementation initiatives, priorities, dependencies, and planning links |
| [Matrix–WhatsApp bridge design](docs/matrix-whatsapp-bridge.md) | Placement and rollout plan for `mautrix-whatsapp` |
| [Architecture Risks and Improvements](docs/architecture-risks-and-improvements.md) | Potential improvements and current risks |
| [Explanation: Design](docs/explanation-design.md) | Design decisions and rationale |
| [Architecture Blueprint](docs/Project_Architecture_Blueprint.md) | Full system architecture |

See [docs/README.md](docs/README.md) for the complete documentation index.
