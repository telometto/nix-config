## Home Manager Modules

Auto-loaded Home Manager modules providing user-level configuration via the
`hm.*` option namespace.

### How It Works

All `.nix` files in this directory (except overrides) are automatically
imported by [hm-loader.nix](../hm-loader.nix). Home Manager is integrated as a
NixOS module, building user configurations automatically for enabled users.

### Directory Structure

| Directory | Purpose | Example Options |
|-----------|---------|-----------------|
| [accounts/](accounts/) | PIM account definitions | `hm.accounts.email.enable`, `hm.accounts.calendar.enable` |
| [desktop/](desktop/) | Desktop environment integration | `hm.desktop.gnome.enable`, `hm.desktop.kde.enable` |
| [files/](files/) | Managed dotfiles and themes | File management, Vesktop themes |
| [programs/](programs/) | User applications | `hm.programs.terminal.enable`, `hm.programs.browsers.enable`, opt-in `hm.programs.gitea.enable` |
| [security/](security/) | User-level SOPS secrets | `hm.security.sops.*` |
| [services/](services/) | User services | `hm.services.gpgAgent.enable`, `hm.services.sshAgent.enable` |
| [overrides/](overrides/) | Per-role, per-host, and per-user overrides | Not auto-loaded — see Override System |

### User SOPS paths

The Home Manager SOPS module uses `%r/secrets` for symlinks and
`%r/secrets.d` for its mount point. `sops-nix` resolves `%r` to the active
user's runtime directory when the user service runs, so these paths follow the
actual runtime UID instead of an evaluation-time UID.

Rendered templates use the user's XDG config directory by default, at
`$XDG_CONFIG_HOME/sops-nix/secrets/rendered/<name>`. Consumers should use the
template option's `path` value rather than reconstructing this path.

### Online accounts

`hm.accounts.online` configures a separate Thunderbird profile using the
existing email, calendar and contact modules. Snowfall enables it only for
`zeno`, reading identity metadata from `VARS.onlineAccounts.zeno` in the private
`nix-secrets` input. OAuth tokens and Proton Bridge credentials remain local
runtime state. See [Snowfall online accounts](../docs/how-to-online-accounts.md)
for privacy limits, the private inventory, provider setup and validation.
Removing declarations does not unregister existing Thunderbird entries; follow
the guide's removal procedure before applying those changes.

`hm.accounts.googleDrive` supplies a SOPS-backed user provider for KDE's native
Google Drive worker. Its packages are installed by the system KDE module.
Snowfall reads `VARS.onlineAccounts.zeno.googleDrive.enable` (default false)
to enable the private provider once its credentials exist. See the
[Drive setup guide](../docs/how-to-google-drive.md) for the required secret and
one-time Google client setup.

### Codex

Codex uses the native Home Manager
[`programs.codex` options](https://github.com/nix-community/home-manager/blob/release-26.11/modules/programs/codex/options.nix)
from `hm-stable`. It is enabled for `zeno` on `snowfall` in the
[user-and-host override](overrides/user/zeno-snowfall.nix). Settings, profiles,
context, hooks, plugins, marketplaces, skills, rules and MCP integration use
that upstream namespace directly. The Codex package comes from the host's
`pkgs`, including any configured package overlay.

The auto-loaded [Codex module](programs/codex.nix) supplies a
[scoped merger repair](../lib/codex-generators.nix) to preserve an existing
mutable configuration's ownership, mode and access ACL. Preservation failures
stop activation before replacing the original file. The repair also checks for
concurrent ownership and ACL changes. Other Home Manager programs keep their
upstream merger. The repair checks its upstream script anchors and fails
visibly when a Home Manager update requires review.

The shared `home.preferXdgDirectories` option controls Codex's directory.
With the repository's enabled XDG preference, Home Manager sets `CODEX_HOME`
to `$XDG_CONFIG_HOME/codex`; disabling that shared preference uses `~/.codex`
and also affects other programs. The former `hm.programs.codex.*` aliases and
per-Codex directory override have been removed. Existing authentication,
sessions, skills and plugins are not moved between these directories
automatically.

`programs.codex.mutableSettings = true` merges declared preferences into the
existing writable `config.toml` during activation. Close Codex and editors that
can write this file, and pause configuration-writing automation before
activation. The merger checks for conflicts but does not lock out other
writers: concurrent changes can abort activation or be lost between its final
check and file replacement. With writers quiesced, declared values win and
undeclared MCP credentials, project trust, and plugin/skill choices remain.
Declaring an MCP transport intentionally removes incompatible fields for that
server: a stdio `command` removes HTTP credentials and URL fields, while a
`url` removes stdio command, argument, working-directory, and environment fields.
Removing a declared setting does not remove it from that file; clear it locally
if needed. Keep tokens and other secret values out of `settings` and all
repository files. Authentication and existing MCP credentials remain local
runtime state.

The [Codex mutable-settings check](../tests/codex-mutable-settings.nix) evaluates
native XDG, legacy-directory, immutable and disabled configurations, then runs
generated activation blocks against temporary public fixtures. Its
[activation tests](../tests/codex_activation.py) cover permission and ACL
preservation, concurrent ACL changes, transport changes, symlinks, dry runs and
failure handling without opening a user's configuration. The Nix file's
header gives a build command using only public inputs; the deployment flake
check is `checks.x86_64-linux.codex-mutable-settings`.

ACL tests require a filesystem with POSIX ACL support. The supplementary-group
case is skipped when the build user has no supplementary group; rerun it
outside the Nix build sandbox with:

```bash
fixture=$(nix build --no-link --print-out-paths .#checks.x86_64-linux.codex-mutable-settings.manifest)
nix shell nixpkgs#acl nixpkgs#bash nixpkgs#python3 --command python3 tests/codex_activation.py "$fixture"
```

### Autotidy

[services/autotidy.nix](services/autotidy.nix) wraps the upstream
[autotidy Home Manager module](https://github.com/prettymuchbryce/autotidy/blob/master/flake.nix).
It provides opt-in `hm.services.autotidy.enable`, `package`, and `settings`
options. The service is enabled only for `zeno` on `snowfall`. Four
non-recursive rules watch the direct contents of the XDG Documents, Pictures,
Videos, Downloads, and Music directories and route matching files into their
category directories:

| Category | Example destination |
|----------|---------------------|
| Documents | `~/Documents/ext.pdf/report.pdf` |
| Pictures | `~/Pictures/ext.jpg/photo.jpg` |
| Videos | `~/Videos/ext.mp4/clip.mp4` |
| Music | `~/Music/ext.mp3/song.mp3` |

The move action creates extension folders on demand. Upstream's `${ext}`
template includes the leading dot; the `ext` prefix keeps these folders
visible. Extension spelling is preserved, so `.JPG` uses `ext.JPG`.
Files recognized by content without an extension use the category's `ext`
folder. Known extensions are matched without regard to case and take
precedence over content detection; MIME filters also recognize supported
formats outside the extension lists.

Files that match no category stay where they are, including unmatched files
in Downloads. Subdirectories, symlinks, common download fragments, editor
backups, and Office lock files are left alone. Name conflicts add a numeric
suffix to the incoming filename, preserving existing destination files.

Settings are generated as `~/.config/autotidy/config.yaml`, the path upstream
uses even when `XDG_CONFIG_HOME` is customized. Edit
`hm.services.autotidy.settings` in the user override instead of editing this
generated file. Home Manager restarts the service when the settings change.

After rebuilding, inspect the user service and preview the configured rules:

```bash
systemctl --user status autotidy.service
autotidy status
autotidy run --dry-run
journalctl --user -u autotidy.service
```

Preview proposed rules before enabling them by writing a separate YAML file
and running `autotidy run --config /path/to/proposed-rules.yaml --dry-run`.
See the upstream [configuration reference](https://prettymuchbryce.github.io/autotidy/configuration.html)
for rule syntax and available filters and actions.

### Base Configuration

[base.nix](base.nix) provides shared defaults for all users:

- Home Manager state version
- Common program settings
- Default enabled modules

### Desktop Auto-Enablement

When a host sets `sys.desktop.flavor`, the corresponding HM desktop module is
automatically enabled for `kde`, `gnome`, and `hyprland`:

```nix
# In host config:
sys.desktop.flavor = "kde";

# Automatically enables:
hm.desktop.kde.enable = true;
```

> **Note:** `sys.desktop.flavor = "cosmic"` does **not** auto-enable an HM
> desktop module. Only `kde`, `gnome`, and `hyprland` are mapped in
> `modules/core/home-users.nix`. A `cosmic` host must enable any HM desktop
> integration explicitly.

#### KDE Configuration Migration

`hm.desktop.kde.extraConfig` has been retired because it accepted settings but
never applied them. Remove any explicit definition, including an empty `{ }`;
definitions now produce a migration error even when the KDE module is disabled.
Set native Home Manager options directly in the appropriate role, host or user
override instead. There is no automatic mapping from the old attribute set.
`hm.desktop.kde.extraPackages` continues to add packages when KDE is enabled.

#### Kaizer desktop shortcuts

Before the first switch, inspect the three shortcuts as the affected KDE
user on Kaizer. **Move aside each verified direct KDE link to a package
launcher in the Nix store, even if it matches the current profile.**
The incoming profile can contain a different launcher. Home Manager skips
symlinks when making backups, so a conflict can stop the entire activation.

```bash
for name in brave-origin steam vesktop; do
  link="$HOME/Desktop/$name.desktop"
  [[ -L "$link" ]] || continue
  printf '%s -> %s\n' "$link" "$(readlink -- "$link")"
done
```

Check the immediate target shown above. Leave links into
`*-home-manager-files/`, unrelated entries and existing backups alone.
Investigate unreadable or unfamiliar targets before switching.

**Home Manager can replace a dangling link without a backup.** If a
launcher has been garbage-collected, the link can still hold its original
target path. Stop until you have preserved each unmanaged dangling link
or explicitly decided to let Home Manager replace it.

Run this Bash example once per confirmed direct KDE shortcut, setting
`name` to `brave-origin`, `steam` or `vesktop`. By default it moves only
links to readable files. Set `preserve_dangling=yes` in the example only
after confirming that the selected link points to a missing launcher.

```bash
name=vesktop
preserve_dangling=no
link="$HOME/Desktop/$name.desktop"
if [[ -L "$link" ]] &&
  [[ ( -f "$link" && -r "$link" ) || ( ! -e "$link" && $preserve_dangling == yes ) ]] &&
  target=$(readlink -- "$link") &&
  [[ $target != /nix/store/*-home-manager-files/* ]] &&
  [[ $target =~ ^/nix/store/[^/]+/share/applications/"$name.desktop"$ ]]; then
  mv -T --update=none-fail -- "$link" "$link.pre-hm"
else
  printf 'Left %s unchanged. Check its target before switching.\n' "$link" >&2
fi
```

If the backup name is taken, choose another and retry. Before switching,
verify that `readlink -- "$link.pre-hm"` (using the chosen backup name)
prints the original target exactly and that the original path is free.
A preserved dangling link still points to the missing file.

After activation, open all three shortcuts and repeat after the next profile
switch. Keep the backups until the launchers have been verified.

### Override System

#### Package Placement

Use native package options at the scope that should receive the package:

| Scope | File | Option |
|-------|------|--------|
| Every physical host | `modules/core/packages.nix` | `environment.systemPackages` |
| Every managed user | `home/packages.nix` | `home.packages` |
| Every host in a role | `modules/role-<role>.nix` | `environment.systemPackages` |
| Every managed user in a role | `home/overrides/role/<role>.nix` | `home.packages` |
| One host, system-wide | `hosts/<host>/packages.nix` | `environment.systemPackages` |
| Every managed user on one host | `home/overrides/host/<host>.nix` | `home.packages` |
| One user on every host | `home/overrides/user/<user>.nix` | `home.packages` |
| One user on one host | `home/overrides/user/<user>-<host>.nix` | `home.packages` |

The `desktop` role covers both desktops and laptops. For example, `asdf-vm`
is declared once in `modules/role-desktop.nix`, so Snowfall, Avalanche, and
Kaizer receive it; Blizzard uses the server role. `dupe-krill` is in
`home/packages.nix`, so every managed user receives it on either role.

System packages are available to all users. A managed user is an enabled
normal user from `VARS.users` whose generated Home Manager profile is enabled.
User package scopes apply to those profiles, not service accounts.

Each file adds to the corresponding native list; it does not replace the
other scopes. No separate package-list enable switch is needed. The former
`hm.programs.packages.enable` and `additionalPackages` wrapper was removed;
use `home.packages` directly for additions.

The shared modules keep `hm.desktop.kde.yakuake.enable`,
`hm.programs.media.protonmail-desktop.enable`, and `hm.programs.gaming.bbe.enable`
enabled by default. Set these to `false` in a host or user override to omit
those applications without disabling the rest of the module.

```nix
# home/overrides/host/<hostname>.nix: every managed user on this host
{ pkgs, ... }: {
  home.packages = [ pkgs.hello ];
}
```

#### Host Overrides

Apply settings to all users on a specific host:

```
home/overrides/host/<hostname>.nix
```

#### Role Overrides

Apply settings to all users on hosts with a specific role:

```
home/overrides/role/<role>.nix
```

#### User Overrides

Apply settings to a specific user on every host:

```
home/overrides/user/<username>.nix
```

Apply settings to a specific user on one host:

```
home/overrides/user/<username>-<hostname>.nix
```

#### Shared Role Modules

`home/overrides/role/ssh-common.nix` is a shared SSH configuration file used by
role overrides. It is not picked up automatically as a standalone role; role
override files that need it import it explicitly.

### Module Pattern

```nix
{ lib, config, ... }:
let
  cfg = config.hm.<category>.<name>;
in
{
  options.hm.<category>.<name> = {
    enable = lib.mkEnableOption "Feature description";
  };

  config = lib.mkIf cfg.enable {
    # Home Manager configuration
    programs.<program>.enable = true;
  };
}
```

### Adding a New Module

1. Create `home/<category>/<name>.nix`
1. Define options under `options.hm.<category>.<name>.*`
1. Implement `config = lib.mkIf cfg.enable { ... };`
1. Module auto-loads via `hm-loader.nix`

### Configuration Composition

Modules are assembled in the following order. Import order does not itself set
Nix option priority; use `lib.mkDefault`, `lib.mkOverride`, or `lib.mkForce`
when definitions may overlap. User-wide defaults should normally use
`lib.mkDefault` so a user-and-host override can replace them.

```mermaid
flowchart TD
    A["1. hm-loader output\nauto-imported home/** modules\n(includes home/base.nix mkDefaults)"] --> B
    B["2. sys.home.extraModules\nhost-wide extra modules for all users"] --> C
    C["3. sys.home.template\nhost-wide base template for all users"] --> D
    D["4. home/overrides/role/<role>.nix (if exists)"] --> E
    E["5. home/overrides/host/<hostname>.nix (if exists)"] --> F
    F["6. home/overrides/user/<user>.nix (if exists)"] --> G
    G["7. home/overrides/user/<user>-<host>.nix (if exists)"] --> U
    U["8. sys.home.users.<name>.extraModules / extraConfig"] --> M
    M["Final Home Manager user config"]
    AD["autoDesktopConfig\nlib.mkDefault hm.desktop.<flavor>.enable\n(kde / gnome / hyprland only)"] -.->|"merged separately"| M
    FRC["lib.mkForce (anywhere)"] -.->|"always wins"| M
```

As a numbered list:

1. Auto-imported HM modules (output of `hm-loader.nix`, includes `home/base.nix` with `lib.mkDefault` values)
1. Host-wide extra modules (`sys.home.extraModules`)
1. Base HM template (`sys.home.template`)
1. Role overrides (`home/overrides/role/<role>.nix`)
1. Host overrides (`home/overrides/host/<hostname>.nix`)
1. User overrides (`home/overrides/user/<user>.nix`)
1. User-and-host overrides (`home/overrides/user/<user>-<host>.nix`)
1. Per-user `extraModules` / `extraConfig` (`sys.home.users.<name>.*`)

`autoDesktopConfig` (`hm.desktop.<flavor>.enable = lib.mkDefault true`) is merged separately — it uses `lib.mkDefault` so any explicit `hm.desktop.*.enable` setting in any layer takes precedence.

`sys.home.template` and `sys.home.users.<name>.extraConfig` are composed as
module definitions. Their package lists combine with each other and with
imported modules. For overlapping scalar settings, use normal Nix priorities:
put `lib.mkDefault` on a shared default if a user should be able to replace it.
Conflicting plain assignments produce an evaluation error.
Module attributes such as `disabledModules` stay at module scope, so a shared
template or per-user `extraConfig` can disable an imported module.

`sys.home.users.<name>.extraModules` adds modules to that user's profile.
Setting `sys.home.users.<name>.enable = false` skips generation of that profile.
Host-owned container profiles on Snowfall, Blizzard, and Kaizer honor this
per-user switch and the global `sys.home.enable` switch as well.
Integrated profiles use the NixOS account's home directory. The builder's
fallback defaults also support user metadata and `/home/<name>`, but those
defaults do not override Home Manager's NixOS account integration.

`lib.mkForce` overrides everything regardless of layer.

### Package and Composition Checks

The `package-scopes` flake check covers role package membership, the shared
package list, per-user composition, module disabling, home-directory selection,
desktop opt-out, and terminal package/Zellij controls. It also checks global
and per-user opt-outs against the actual container profile declarations on
Snowfall, Blizzard, and Kaizer with synthetic users and minimal external schemas:

```bash
nix build .#checks.x86_64-linux.package-scopes
```

For a public-only evaluation without the private input, use the command in
[tests/package-scopes.nix](../tests/package-scopes.nix). It reports the same
cases as JSON; every result should be `true`. It uses synthetic users and
does not activate Home Manager or read user files.

### Related Documentation

- [Home users module](../modules/core/home-users.nix) — Builds HM configs
- [Home options module](../modules/core/home-options.nix) — `sys.home.*` options
- [Architecture Blueprint](../docs/Project_Architecture_Blueprint.md)
