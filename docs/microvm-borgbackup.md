# Reusable MicroVM Borg backup lifecycle (R-04)

Source extraction prepared 2026-12-05. This document describes source and
synthetic checks, not a successful archive or restore. Provider restrictions,
credentials, capacity, independent key recovery and an isolated Matrix restore
remain operator acceptance gates. R-04 stays optional for Pocket ID, OIDC and
the WhatsApp bridge.

## Interface and ownership

The auto-loaded [module](../modules/services/microvm-borgbackup.nix) exposes
`sys.services.microvmBorgbackup.enable` and `jobs.<name>`. Each caller supplies
the VM instance name, exact ZFS dataset/mountpoint, snapshot name (defaulting
to the job name),
required and optional image filenames, selected-images versus whole-directory
archive mode, repository/archive name, schedule, runtime credential paths,
SOPS dependency and optional existing failure-notification unit.

The [compiler](../lib/microvm-borg-job.nix) owns the shell lifecycle, Borg
settings and unit relationships. Callers cannot supply lifecycle shell
fragments. Storage inventories remain authoritative in
[Immich](../vms/immich-storage.nix) and [Matrix](../vms/matrix-storage.nix).
Blizzard passes their image lists; it retains storage assertions, SOPS
declarations, separate repository/credential selection and existing Pushover
notification services in its [backup caller](../hosts/blizzard/services/backup.nix).
Declare the dataset explicitly: the generic module does not infer ZFS topology
from a mount path. Blizzard retains its existing mount-path mapping, checked
against ZFS before any interruption.

At most one enabled job may target each `vmName`. The module rejects duplicate
VM targets even when repositories, snapshots or schedules differ: overlapping
stop/snapshot/restart lifecycles could capture a running guest. Each enabled
job must also exclusively own its `(dataset, snapshotName)` pair, including
when jobs target distinct VMs: replacement or cleanup must not remove another
job's upload source. The same snapshot name may be used on different datasets.
Disabled jobs reserve neither a VM nor a snapshot. Multiple enabled jobs for
distinct VMs and snapshot references remain supported.

## Preserved job behavior

| Behavior | Immich | Matrix |
| --- | --- | --- |
| Schedule, persistent timer | 03:30 daily | 04:30 daily |
| Archive prefix | `blizzard-immich` | `blizzard-matrix` |
| Input selection | Three declared image files | Whole snapshot VM directory, including a present bridge image |
| Key/repository/passphrase | Existing Immich-specific paths/repository | Separate Matrix paths/repository |
| Passphrase metadata preflight | Existing nonempty-file check | Nonempty, root-owned, mode 0400 |
| SOPS ordering | Existing behavior | Requires and orders after secret installation |
| Borg behavior | `borg14`, repokey-blake2, zstd/3, no init or prune | Same |

Both jobs require root-owned SSH keys (0400/0600) and pinned known-hosts
files (0400/0600/0644). They verify credentials and the exact ZFS mountpoint,
preflight the existing repository, and require an already-active VM before
stopping it. An intentionally stopped VM is never wanted/required/started
by the backup. Startup ordering waits for network, multi-user and the VM.

After stop, replace only the job's named stale snapshot, create a snapshot,
validate every required image and any present optional image, restart and
verify the VM, then upload. Guest filesystems are never loop-mounted. The
exit hook retries restoration when setup failed and cleans the snapshot;
cleanup failure remains a failed job. Shell-escaped credential paths are
equivalent to the previous simple paths; fixture assertions use the escaped
form. Catchable TERM/INT cancellation now explicitly exits through the
upstream EXIT hook.
Snapshot creation attempts are tracked before invoking ZFS, so TERM delivered
as the command completes cannot skip cleanup of the newly created snapshot.

## Public validation and limits

`checks.x86_64-linux.microvm-borgbackup` evaluates the real Blizzard caller
against public synthetic option declarations, compares repositories, schedules,
selected paths, credential separation, independent VM enablement, disabled
output and unit ordering. It rejects multiple enabled jobs targeting one VM
or owning the same dataset/snapshot pair, while allowing disabled duplicates
and the same snapshot name on different datasets. It also rejects empty or
duplicate image declarations. It then executes the **pinned
upstream NixOS Borg runner** with fake Borg, systemctl,
ZFS and stat boundaries. All files, images and credentials are synthetic in
the Nix build sandbox; no host or provider operation runs.

Runtime fixtures cover selected-image/whole-directory inclusion, optional
absence/type, credentials/permissions, wrong mountpoint, repository preflight,
inactive VM, stop/snapshot/upload failures, missing required image, stale
snapshot replacement, restart retry, cleanup failure and catchable cancellation.
They establish runner ordering and failure behavior, not real ZFS/Borg
interoperability or full systemd cgroup cancellation behavior. SIGKILL, host
power loss and simultaneous process-group termination cannot be repaired by
a shell EXIT hook; inspect VM/snapshot state and use the service runbook for
manual recovery. A source test is not operational recovery acceptance.

## Remaining operator gates

Keep the [Immich](immich-backup.md) and [Matrix](matrix-backup.md) provisioning
and recovery procedures. Do not infer that a declared timer is deployed or
that daily scheduling proves a 24-hour RPO.

Before relying on a Matrix archive, verify a separate restricted append-only
backup identity, quota/headroom and key recovery; retain an independently
recoverable repository key. Record one authorized archive, restart-before-upload
and cleanup, then restore its baseline plus enabled bridge state into empty
isolated staging. Keep production DNS, publication, federation and peer
contact disabled before boot. Verify PostgreSQL/Synapse/MAS, representative
rooms/media, identity and encryption keys, bridge recovery when present,
duration and manual steps. No real archive, provider provisioning, secret
access or restore was authorized or performed in this source change.
