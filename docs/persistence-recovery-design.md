# R-14 persistence inventory and recovery design

Status: source-derived inventory plus a public disposable persistent-root
recovery baseline, 2026-12-05, based on main `6e802366a`. No actual disk, mount,
snapshot, identity, pool or running host was queried or changed. The fixture
uses only its newly generated virtual disks and synthetic data/keys. R-14 is
In progress; physical recovery objectives and storage facts remain unknown.
No physical reinstall, tmpfs root or noexec policy is implemented.

## Current source boundary

Blizzard declares an ext4 root, vfat `/boot` and swap in its
[hardware file](../hosts/blizzard/hardware-configuration.nix). Its
[boot module](../hosts/blizzard/boot.nix) imports `tank`, `rpool` and `flash` and
requests encryption credentials. Pool names, `/enc` path components and imports
do not establish actual topology, encryption roots, mount properties, capacity
or health. This is not a ZFS-root design.

[Sanoid](../hosts/blizzard/storage/zfs.nix) recursively covers declared rpool and
flash policy with media/transfers exceptions. Snapshots are not an independent
backup and do not establish restore acceptance. Disko is available to physical
hosts, but [Snowfall's tracked example](../hosts/snowfall/disko.nix) is commented
out at this revision, while [Avalanche has an active Btrfs layout](../hosts/avalanche/disko.nix).
Neither is Blizzard's partition plan. Separate reinstall worktrees or historical
notes must not be treated as the checked-out host layout.

## Persistence manifest

The manifest below records public declarations and unresolved requirements.
It does not assert that a path exists, contains data, is currently mounted or
has a usable backup. Owner means the owning component, not an accepted recovery
operator. RPO (acceptable data loss) and RTO (acceptable recovery time) are
**unselected for every row**; no target is inferred from a timer or snapshot.

| ID | State / public declaration | Owner and startup dependency | Recovery requirement / current evidence |
| --- | --- | --- | --- |
| P-01 | OS root and `/boot`; ext4/vfat | Physical host, firmware and bootloader | Rebuild committed OS configuration only after an approved device plan; retain usable boot entries and test console selection. No reinstall image or Blizzard layout exists |
| P-02 | Nix store, database, profiles and GC roots under `/nix` | Nix daemon, boot generations, host/guest runners | Decide retained store versus rebuild/redownload. Preserve GC-safe known-good closures **and** profile/boot entries; R-12's retention/reboot evidence remains open |
| P-03 | Lanzaboote PKI bundle declared `/var/lib/sbctl` | Boot trust and firmware enrollment | Protected identity material, not a rebuildable cache. Independent recovery and firmware/recovery-media procedure are unverified; no file was read, hashed or inspected |
| P-04 | Declared host SSH/SOPS identities; user/root builder, deployment and backup key path references | SSH trust, private-input resolution, SOPS and backup access | Record independent recovery ownership without copying values. Losing OS-local identities can block intact guest/data pools. Presence, contents and recoverability are unverified |
| P-05 | Machine identity, Tailscale enrollment/SSH state, user identity | Networking and access before remote maintenance | Confirm effective state locations and whether recovery preserves or reenrolls identity. Prevent an isolated recovery clone and original identity from going online together |
| P-06 | Guest images/lifecycle state below declared `/flash/enc/vms/<name>-vm/` | Host imports/unlock, mounts, runner installation, guest services | Preserve application/database images consistently. Recreate sockets/generated links; reconcile declared/current/manually updated runner provenance before starting guests |
| P-07 | Guest `persist.img` at `/persist`, including declared SSH host keys used by SOPS | Guest persistent mount before systemd secret installation | Restore guest identity with its workload state. Regenerating keys is an explicit trust/secret-provisioning change; no keys or encrypted files were inspected |
| P-08 | `/rpool/unenc/media/data` shared into `/data`; Samba's separate `/rpool/unenc/destroyme` declaration | Storage, virtiofs and consuming media/file services | Retain content, UID/GID, ACLs/xattrs and write semantics. These are independent data from guest state images; media snapshot exclusions and the share's name do not prove expendability |
| P-09 | Subtitle-pod binds under declared `/rpool/unenc/apps/docker`; model caches and other container state | Quadlet, binds, UID mapping and workload migration | Classify each bind/layer/model as durable or rebuildable. Resolve effective rootful/rootless storage/auth paths; disabled declarations do not prove historical data is absent |
| P-10 | CrowdSec engine data/credentials, alert deduplication state, Traefik data/dynamic files | Edge detection, secret installation and routing | Preserve or deliberately recreate each item; separate credentials from event/history data. No complete host-service recovery procedure is accepted |
| P-11 | Grafana/Prometheus/VictoriaMetrics/Scrutiny/Samba and other native service state | Effective native modules and mounts | Confirm effective state, schemas and restore order through approved inventory. Versioned configuration alone does not restore metrics, databases, users or application history |
| P-12 | Journals and optional R-02 security-log spool/remote archive | Journald, reader/uploader, provider and recovery identity | Define forensic retention separately from service availability. Archive host roles are disabled; provider, capacity, independent recovery and notifications remain unaccepted |
| P-13 | User homes, XDG config/data/state, projects and untracked/local files | Human operator and controller environment | Inventory independently. Git recovers committed source, not untracked work, local documents, application state or credentials. Keep rebuildable caches separate from durable user data |

Owning sources include [secure boot](../modules/boot/secureboot.nix),
[host SOPS declarations](../modules/core/sops.nix),
[guest identity/secret ordering](../vms/sops-base.nix),
[host VM storage](../hosts/blizzard/virtualisation/microvms.nix),
[runner installer](../lib/microvm-install-services.nix),
[shared media](../vms/media-storage.nix),
[Samba](../hosts/blizzard/storage/samba.nix),
[container binds](../containers/subtitle-stack.nix),
[CrowdSec](../hosts/blizzard/security/crowdsec.nix),
[local investigation state](../hosts/blizzard/monitoring/crowdsec.nix) and
[Traefik](../modules/services/traefik.nix). Effective paths not established by
these declarations remain inventory questions, not guessed defaults.

### Guest consistency sets

| Workload | Source-declared images / consistency boundary | Remaining restore evidence |
| --- | --- | --- |
| Immich | `immich-state.img`, `postgresql-state.img`, `persist.img`, from [one inventory](../vms/immich-storage.nix) | Application/library and DB must agree; separately account for all actual external data. Existing selected-image Borg wiring is not an independently accepted restore |
| Matrix | Synapse, PostgreSQL, MAS and persist images; present optional bridge image from [one inventory](../vms/matrix-storage.nix) | Restore the complete selected directory/consistency set, identities, DB and crypto/bridge state; verify existing [isolated recovery gates](matrix-backup.md) |
| Other guests | Per-guest volumes plus the library's persist image; host selection and module declarations | Inventory all selected and historical images, image/share ownership and format compatibility. Declared capacity is not measured usage or a backup guarantee |

R-04's reusable backup extraction is optional tooling. R-14 needs recovery
evidence for the chosen workloads regardless of which backup implementation is
used; it does not make R-04 a prerequisite for bridge or OIDC work.

## Two distinct recovery outcomes

**OS disk loss with data intact:** use approved recovery media and a separately
reviewed OS-device plan; restore boot/rebuild/secret authority through its normal
private recovery procedure; import/unlock retained storage without reformatting;
verify mount identities/ownership and known-good source; then start workloads in
dependency order and record health/current/booted identities.

**Data/pool loss:** an OS reinstall is insufficient. Restore independent verified
backups into a separate empty recovery target, restore the appropriate identity
and application/database consistency sets, verify content/schema/permissions and
read/write behavior, then choose a separately approved cutover. Snapshots on the
lost pool, declarative disk creation and an old Nix generation do not recover
lost application data or reverse a database-format migration.

No physical device IDs, capacity assumptions or destructive command recipe is
copied into this proposal. Physical inventory, protected-identity recovery,
provider scope and destructive steps need their own explicit authorized scope.

## Disposable baseline and further acceptance

1. Start with a public-only UEFI fixture, two synthetic virtual disks (replaceable
   OS, retained data), one small stateful workload, synthetic identities and a
   serial console. Select no Blizzard devices, private inputs or real keys.
1. Write/verify deterministic workload data, identity fingerprints and ownership.
   Replace only the disposable OS disk, rebuild/reconnect retained data, and
   prove unchanged workload/SSH identity, mount ordering and application reads
   and writes. Missing/locked data must fail closed before empty state is created.
1. Separately restore a synthetic independent backup into an empty data target.
   Verify hashes, UID/GID/ACL/xattr semantics and application/database operation;
   interrupt restoration and prove partial state is not accepted as healthy.
1. Only after the persistent-root baseline passes, introduce tmpfs root and an
   explicit persistence manifest as a separate fixture/PR. Test reboot, bounded
   RAM/tmp growth, logs, secrets ordering, rootless/container state and caches.
1. Introduce noexec experiments separately. Test local build outputs in scratch,
   remote-builder outage, executable Nix store/virtiofs, guest runners, helper
   scripts, container layers, rebuild/rollback/GC and console recovery. Noexec
   does not stop an interpreter from reading a script; it is not general code
   execution prevention.
1. Add disposable file-backed ZFS import/unlock/mount failure cases before claiming
   Blizzard compatibility, then the actual Cloud Hypervisor/virtiofs path. Existing
   QEMU/store-on-disk lifecycle tests do not establish that compatibility.

The [public kernel fixture](../tests/persistence-recovery-runtime.nix), exported
as `checks.x86_64-linux.persistence-recovery-runtime`, implements the first
persistent-root baseline. It boots UEFI with a replaceable OS overlay and one
retained ext4 disk, a synthetic SQLite workload and newly generated synthetic
SSH identity. It removes only harness-created image files while QEMU is stopped.
A fresh OS overlay must lose an OS-only marker while retaining data, identity,
UID/GID, named ACL and xattr behavior and accepting a database write.

The fixture then quiesces the workload and keeps a checksummed numeric-owner/
ACL/xattr archive on the controller outside both virtual disks. After data-disk
replacement, missing or empty storage must deny workload startup without
creating an empty database. Interrupted staging and a checksum-corrupted restore
must stay unhealthy. The same checksum-gated publisher is used by both the
rejected and successful restore; it publishes a validated staging directory and
writes its readiness marker last. Restored data, synthetic SSH fingerprint and
metadata must match before the workload performs its next database write.

This is a synthetic QEMU/UEFI test, not a Blizzard installer or recovery image.
The synthetic SSH fingerprint is checked offline; actual SSH/SOPS access,
firmware enrollment, encryption, ZFS, guest consistency sets, Cloud Hypervisor
and virtiofs remain untested. Tar consistency here covers a stopped SQLite
workload; it does not establish a safe PostgreSQL or live-guest backup method.
A backup outside these two test disks is not production provider/recovery proof.

Its public system image and driver build, including Python type/lint checks,
pass locally. On 2026-12-05, source revision
`3f72dfcce67c6d64427c4dc2ea1945801b104f83` passed the full
[Flake Check](https://github.com/telometto/nix-config/actions/runs/47477323845)
in KVM CI. All six recovery subtests passed, including fresh OS reconnection,
missing-state denial, interrupted/corrupt restore rejection and verified restore
with preserved metadata and subsequent writes. The VM has not run locally because
`/dev/kvm` is unavailable. This does not set real RPO/RTO or accept any topology.
Physical migration follows R-12's rollout/retention/console acceptance and
R-13's authority/service compatibility evidence. Keep later tmpfs/noexec/ZFS
experiments and every real disk operation separately scoped.

## Decisions for `codex/r14-persistence-recovery-design`

| Decision | Answer needed before the next implementation slice |
| --- | --- |
| Recovery objective | Per manifest/workload owner, acceptable loss and recovery time; which histories/content may be rebuilt or discarded? |
| Failure scope | Which real failure scope/workloads should follow the synthetic OS-loss and data-loss baseline, and in which approved disposable lab? |
| Independent recovery | Which protected boot/SSH/SOPS/backup identities and workload backups are independently recoverable, by whom, and through what existing private procedure? |
| Storage facts | Authorized topology/encryption/mount/capacity inventory and exclusions; no inferred layout from pool/path names |
| OS direction | Retain persistent root initially, and whether later tmpfs/persistence/noexec experiments are worth pursuing |
| Acceptance and cutover | Console/recovery-media owner, R-12/R-13 evidence, loss/recovery thresholds and a separately authorized physical window |

Validation includes public source/link review, formatting and static checks,
CI-selection tests, the built synthetic system image/driver and the successful
KVM runtime fixture. No actual host storage, identity, snapshot, restore or
deployment operation was performed.
