# Adopt the MicroVM Library Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make the public MicroVM library the default and remove equivalent local guest scaffolding.

**Architecture:** The root flake supplies the locked library and deployment inputs to its constructor. A small local adapter keeps registry/network policy; guest modules enable reusable profiles where their behavior is compatible and retain deployment overrides.

**Tech Stack:** Nix flakes, NixOS, microvm.nix, treefmt, GitHub Actions.

**Spec:** `docs/superpowers/specs/2026-11-30-adopt-microvm-library-design.md`

## Global Constraints

- Preserve guest names, network identities, disk filenames, sizes and mount points.
- Keep `/persist/ssh` and both existing SSH host key paths; add no SSH image.
- Preserve service flags, ownership, disabled/staged states and runtime secret wiring.
- Do not inspect private payloads, switch hosts, merge PRs or remove user data.
- Work in the managed `adopt-microvm-library` worktree on a new `codex/` branch.

## Review Focus

- Native profile defaults must not start a second custom torrent, Usenet or browser service.
- Static-user services must retain their existing state mount instead of moving it into `/var/lib/private`.
- Registry-driven dedicated networks and VPN return routes must still evaluate identically.
- Shared Matrix/Immich storage manifests and Jellyfin's staging gate must remain authoritative.
- Following deployment inputs must not accidentally update unrelated lock nodes or duplicate upstream MicroVM imports.

### Task 1: Required constructor and deployment contracts

**Files:** `flake.nix`, `flake.lock`, `vms/flake-microvms.nix`, `vms/mkMicrovmConfig.nix`, `vms/legacy-microvm-config.nix`, `tests/microvm-library.nix`, `tests/microvm-library-dev.nix`.

**Interfaces:** Consume `inputs.nix-microvms.lib.mkMicrovm` and `lib.mkMicrovmConfig`; produce the same 28 guest output names and the existing import-shaped registry adapter.

- [x] Replace the fallback comparison with independent public contracts for registry infrastructure, custom volume/share/routes, invalid networks, constructor argument forwarding and library-backed guest composition. Confirm required-library construction fails before wiring it.
- [x] Add the published input pinned to the tested revision, following deployment inputs; make construction and the adapter require it, and delete the legacy implementation.
- [x] Register the public check, keep an explicit public-only local entry point, and run it with real upstream modules.
- [x] Commit the required integration once the contracts pass.

### Task 2: Reusable guest baseline and compatible profiles

**Files:** `vms/base.nix`, `vms/mkArrVm.nix`, compatible `vms/<name>.nix` entries, `tests/microvm-library.nix`.

**Interfaces:** Consume the library's `nixosModules` and `microvmServices` options; preserve native service settings, existing state images, and the local deployment interface from Task 1.

- [x] Add public evaluation contracts for migrated service state, ports, service ownership and SSH keys. Check library-profile enablement against the pre-migration guests.
- [x] Use the library baseline for common hardening, administrative account and zram. Preserve the local SSH key layout and avoid duplicate store/SSH volumes.
- [x] Replace equivalent service-volume boilerplate and simple wrappers with profiles/native overrides. Keep custom service compositions and shared storage manifests; explicitly preserve static-user backing mounts and legacy names.
- [x] Run the public guest contracts and affected existing checks; commit the compatible cleanup.

### Task 3: Documentation, review and PR

**Files:** `vms/README.md`, `docs/reference-architecture.md`, `docs/reference-ci.md`, associated plan and validation notes.

**Interfaces:** Document the required public input and the remaining local deployment policy; produce a reviewable stacked PR.

- [ ] Document the active library boundary, remaining specialized compositions, update/override commands and deployment checks.
- [ ] Run `git diff --check`, formatting, applicable Nix/statix checks and public contracts. Run complete evaluation through current CI without inspecting private inputs locally.
- [ ] Obtain an independent whole-branch review, address material findings, and run the affected checks again.
- [ ] Commit, push, open and attach the follow-up PR; report CI status and deployment limitations accurately.
