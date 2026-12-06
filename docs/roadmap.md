# Project roadmap

> Last reviewed: 2026-12-05

This is the repository's curated portfolio of meaningful initiatives that may
be worth implementing. It is a planning index, not a task tracker, deployment
record, or live GitHub status board.

## How to use this roadmap

- Keep one row per meaningful outcome, architectural decision, or multi-step
  change. Individual bugs, routine maintenance, and detailed checklists belong
  in GitHub issues or the linked planning document.
- Candidate ideas are welcome. Add the desired outcome, area, horizon, status,
  dependencies, next action, a source link, and relevant code paths before
  adding an item.
- Keep GitHub issues as the actionable task tracker. Keep design decisions,
  evidence, acceptance gates, and operational procedures in detailed documents.
- Update this file when an initiative is added, reprioritized, blocked, started,
  completed, or dropped. Update the review date when the roadmap is meaningfully
  reviewed; do not synchronize it automatically with every commit or pull
  request.
- Record dependencies explicitly. An initiative is Blocked when a dependency,
  approval, or evidence gate prevents it from starting or continuing.
- Dates are optional. Add a Review by date only when an external deadline or
  deliberate reconsideration date makes one useful.
- Move completed and dropped initiatives to the archive instead of deleting
  them. Preserve the final state and the reason.
- The table is the primary view. Add a small Mermaid dependency graph only if
  the active dependencies become difficult to understand from the table.

### Status

| Status | Meaning |
| --- | --- |
| Candidate | Worth remembering, but not yet being shaped or committed |
| Shaping | Scope, design, evidence, or trade-offs are being clarified |
| Ready | The outcome and next step are clear; no implementation is underway |
| In progress | Implementation or an approved operational change is underway |
| Blocked | Progress is waiting on a dependency, approval, or evidence gate |
| Done | The intended outcome is accepted and complete |
| Dropped | Deliberately not pursuing the initiative |

### Horizon

| Horizon | Meaning |
| --- | --- |
| Now | Current focus or an active operational follow-up |
| Next | Expected after the current focus or its dependencies |
| Later | Worthwhile, but not yet sequenced |
| Someday | Plausible idea without a commitment |

### Priority and remaining effort

| Priority | Meaning |
| --- | --- |
| P1 | Security exposure or a prerequisite for controlled operations |
| P2 | Bounded platform improvements and identity/integration follow-ups |
| P3 | Optional capability or a larger architecture/recovery design |

Remaining effort includes implementation and acceptance. Small, medium, and
high are relative scope estimates, not delivery dates. A small preparation
step can start before the initiative's runtime dependencies are satisfied.

## Active initiatives

Rows are ordered by priority and dependency sequence. Horizons describe the
overall initiative; small independent preparation can start earlier. The
R-08 source work is now accepted and archived. R-09's deployment-record
contract remains a small foundational start. Reconcile R-15's enabled source with its runbook
before another Matrix deployment.

The 2026-12-04 review covered all 14 active entries against main revision
`ba644bb5208cc2d8bc763dd85cc5d4df6318a327`, using owning source, test contracts,
and dated public PR metadata. Source enablement and fixture results do not
establish deployment, live health, recovery, or current CI success. Detailed
plans still need their pinned-version evidence and recorded acceptance
refreshed before execution. The referenced August 13 intrusion audit is absent
from this checkout; use the available handoff and finalized audit links below.

R-08 closed on 2026-12-05 after exact-revision CI/review and merged PR #7431.
Its accepted inventory/consistency checks remain the baseline for R-16.

| ID | Priority | Initiative / desired outcome | Area | Horizon | Status | Remaining effort | Depends on | Findings and next action | Relevant paths | Planning details |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| R-02 | P1 | Restore forensic HTTP detection and client attribution, with durable security-log retention | Observability / Security | Now | In progress | Medium engineering; substantial acceptance | Archive provisioning, capacity, provider restrictions, independent recovery and notifications | HTTP fixes and the disabled archive exist. Added disabled native auditd execution metadata, bounded argument filtering, kernel/dispatcher loss status, Alloy and archive ingestion with public failure fixtures. KVM CI passed normal capture/redaction, queue/peak and zero-loss assertions, bounded plugin-backpressure/recovery, kernel-rate/backlog loss and incomplete-status faults. Decide raw-argument retention and finish production pressure sizing, journal loss/absence alerts, measured capacity/provider/recovery/live HTTP gates before passing evidence to R-13 | [crowdsec.nix](../hosts/blizzard/security/crowdsec.nix), [archive module](../modules/services/security-log-archive.nix), [archive implementation](../packages/security-log-archive/), [HTTP check](../tests/crowdsec-http.nix) | [Execution telemetry and decisions](execution-audit.md), [Archive operations and gates](security-log-archive.md), [HTTP acceptance](crowdsec-http-detection.md), [Blizzard handoff](2026-08-14-blizzard-paranoid-nixos-handoff.md) |
| R-07 | P1 | Scope host service exposure to intended interfaces and sources, with IPv4/IPv6 parity | Networking / Security | Next | In progress | Guard prepared; host policy and acceptance remain | Explicit LAN/Tailscale access contract; R-12 for controlled rollout | Added a disabled dual-family pre-INPUT host guard, rendered failure/rotation tests and disposable kernel fixture. No host or forward policy changed. Complete the source/IPv6 access matrix, choose NFS and helper consumers, then implement host and DNAT/FORWARD policies with management recovery and live Tailscale acceptance | [Blizzard networking](../hosts/blizzard/networking.nix), [storage services](../hosts/blizzard/storage/), [VM forwards](../hosts/blizzard/virtualisation/microvms.nix), [subtitle helpers](../containers/subtitle-stack.nix) | [Host guard and access decisions](host-ingress.md), [Blizzard handoff](2026-08-14-blizzard-paranoid-nixos-handoff.md), [draft #7228](https://github.com/telometto/nix-config/pull/7228), [network-policy ADR](adr/0002-enforce-host-owned-microvm-network-policy.md) |
| R-09 | P1 | Make container and deployment provenance reviewable | Supply chain / Operations | Now | In progress | Source prepared; disposable image/deployment acceptance remains | R-12 for record capture and operational acceptance | Versioned redacted receipt schema/validator, negative fixtures and central digest pins cover Quadlet and all nine Trigger services. Review runtime compatibility and configured overrides in CI; validate actual image/deployment/rollback receipts on a disposable target | [record schema](../lib/deployment-record.schema.json), [OCI inventory](../lib/oci-images.json), [public check](../tests/deployment-provenance.nix) | [Contract, update policy and acceptance](deployment-provenance.md), [draft #7228](https://github.com/telometto/nix-config/pull/7228) |
| R-12 | P1 | Establish Snowfall-controlled, flake-native Blizzard deployment with reviewable provenance | Supply chain / Operations | Next | In progress | Source prepared; substantial disposable/live acceptance | R-09 record contract; R-07 management-access requirements | Stacked on R-09: pinned deploy-rs, existing Blizzard configuration reference, normal-user interactive sudo, explicit deploy CI and target-free prepared records are implemented. Prove password handling, health/failure/rollback, complete final receipts, GC-safe generations/boot entries and console recovery on a disposable target. Auto-upgrade remains unchanged until accepted cutover | [flake.nix](../flake.nix), [auto-upgrade module](../modules/services/auto-upgrade.nix), [GC policy](../modules/core/nix.nix), [CI evaluator](../.github/scripts/evaluate-flake-outputs.sh) | [Blizzard handoff](2026-08-14-blizzard-paranoid-nixos-handoff.md), [Controlled deployment source and decisions](controlled-deployment.md), [CI reference](reference-ci.md), [deploy-rs](https://github.com/serokell/deploy-rs) |
| R-13 | P1 | Establish a host/VM paranoid baseline with service-specific exceptions and explicit admin exposure | Security / Operations | Next | In progress | Downloader source implemented; broader policy and compatibility remain | R-02 telemetry, R-07 source scope and R-12 controlled rollout for acceptance | Added shared systemd hardening to custom qBittorrent/SABnzbd units with explicit existing state/media writes, native contracts and a real-process disposable fixture. Authority/exception inventory preserves accepted wheel/Nix/sudo/Sandfly policy and the current library adapter. The real-process kernel fixture passed sandbox/privilege controls and both version APIs before/after restart in CI. Finish real helper/storage/VPN compatibility, AppArmor/process-label evidence and open SSH/builder/guest-recovery decisions before controlled rollout | [security modules](../modules/security/), [Nix policy](../modules/core/nix.nix), [qBittorrent](../modules/services/qbittorrent.nix), [SABnzbd](../modules/services/sabnzbd.nix), [VM base](../vms/base.nix) | [Blizzard handoff](2026-08-14-blizzard-paranoid-nixos-handoff.md), [draft #7228](https://github.com/telometto/nix-config/pull/7228), [Downloader hardening and authority decisions](downloader-hardening.md), [architecture reference](reference-architecture.md) |
| R-05 | P2 | Establish the Pocket ID foundation and prove recovery | Identity / Security | Next | Shaping | Common acceptance prepared; operator policy and recovery rehearsal remain | SMTP/signup/recovery decision; R-03 (Done) | Public package identity refreshed to 2.19.3 and source behavior reconciled with the mail-enabled proposal. Choose SMTP-free invitations/admin recovery or mail-enabled administrator-created users; then prove two admin passkeys, fallback, independent recovery material and isolated restore. Source configuration prep can continue; R-04 remains optional | [Pocket ID guest](../vms/pocket-id.nix), [host selection](../hosts/blizzard/virtualisation/microvms.nix) | [Policy decision and acceptance receipt](pocket-id-foundation.md), [operations](pocket-id.md), [migration proposal](pocket-id-migration-plan.md) |
| R-15 | P2 | Add `mautrix-whatsapp` as a durable, narrowly scoped Matrix appservice without a public bridge endpoint | Matrix / Integration | Now | In progress | Runbook and disposable lifecycle validated; live acceptance remains | R-03 (Done); private provisioning and operator account/login acceptance | Enabled production source and its Synapse registration dependency are documented. Public systemd fixture covers boot, missing environment, coordinated rotation, PostgreSQL recovery and persistent state with real registration/PostgreSQL and synthetic consumers. Disposable KVM CI passed boot, rotation, PostgreSQL restart/crash and reboot persistence; verify live listeners/permissions/egress and QR/media/recovery separately; R-04 remains optional | [bridge module](../vms/matrix-whatsapp.nix), [production output](../vms/flake-microvms.nix), [lifecycle fixture](../tests/matrix-whatsapp-lifecycle.nix) | [Bridge source, lifecycle and operator gates](matrix-whatsapp-bridge.md) |
| R-06 | P2 | Migrate enabled services to Pocket ID OIDC one service at a time | Identity / Services | Later | Blocked | Grafana/Gitea/MAS source interfaces prepared; serial runtime cutovers remain high effort | R-05 for new runtime cutovers; preparation can start independently | Disabled Grafana, Gitea coexistence and MAS upstream interfaces now preserve runtime credentials, authenticated linking and recovery. Native MAS parser and public negative contracts pass; Gitea source registration stays manual through the protected admin UI. Revalidate Immich, then Grafana Blizzard/Snowfall, Gitea and MAS last, with linking, recovery/rollback and seven clean days per activated cutover | [Grafana interface](../modules/services/grafana.nix), [public check](../tests/grafana-oidc.nix), [Immich](../vms/immich.nix), [Gitea](../vms/gitea.nix), [Matrix/MAS](../vms/matrix-synapse.nix) | [Grafana preparation](grafana-oidc.md), [Gitea/MAS preparation](identity-oidc-preparation.md), [migration plan](pocket-id-migration-plan.md), [service research](pocket-id-service-support.md) |
| R-04 | P3 | Optionally extract reusable MicroVM offsite backup and rehearse a Matrix restore | Backup / Reliability | Someday | Candidate | Medium | Operator prioritization, restricted repository access and isolated recovery environment | Both service jobs exist, but lifecycle hooks are duplicated and restore is unproven. If selected, extract without changing image-selection, credential-separation or restart-before-upload behavior; add failure/cleanup fixtures and complete isolated Matrix recovery. This does not block bridge or OIDC work | [Borg wrapper](../modules/services/borgbackup.nix), [existing jobs](../hosts/blizzard/services/backup.nix), [Matrix inventory](../vms/matrix-storage.nix), [Immich inventory](../vms/immich-storage.nix) | [Optional work package B](matrix-hardening-plan.md#work-package-b-reusable-microvm-offsite-backup), [Immich operations](immich-backup.md), [Matrix recovery](matrix-backup.md) |
| R-10 | P3 | Decide and, if approved, implement Paperless mail ingestion with a split-mode Proton Bridge boundary | Mail / Services | Later | Shaping | Disabled prerequisites repaired; workflow choice and ingestion acceptance remain | Operator address/sender/format/folder and NFS-ingress decisions | Runtime key now uses the current native shared environment interface; Bridge initialization is private, fail-fast and preserves unmatched keychain state. Public fixtures cover both. Host/VM stay disabled; actual split mode/listeners, rule/IMAP credentials, review/replay, limits and rotation/restore require the chosen workflow and operator acceptance | [Paperless module](../modules/services/paperless.nix), [Bridge initializer](../lib/protonmail-bridge-init.nix), [public check](../tests/paperless-preparation.nix) | [Prerequisites, decisions and remaining gates](paperless-mail-preparation.md), [service-mail architecture](service-mail-architecture.md) |
| R-16 | P3 | Separate guest MicroVM configurations into an independently updatable flake | Platform / MicroVM | Later | Shaping | Ownership/contract design prepared; extraction and acceptance remain | Platform/ownership decision and canonical host/guest dependency, identity and state contract | Added a standalone ownership/contract proposal and dependency-closure/acceptance sequence. Existing guest-only updates and reusable library are retained; no repository, export or deployment reference changed. Choose platform/owners and a cycle-free canonical contract before extraction; change host flake and updater together and prove external authentication/state/reconciliation | [guest assembly](../vms/flake-microvms.nix), [host adapter](../hosts/blizzard/virtualisation/microvms.nix), [registry](../vms/vm-registry.nix), [lifecycle check](../tests/microvm-lifecycle.nix) | [Guest deployment contract and decisions](guest-deployment-contract.md), [Existing VM-only updates](../vms/README.md#vm-only-updates), [draft KubeVirt base #5894](https://github.com/telometto/nix-config/pull/5894). Keep host orchestration/publication/network policy here; share one contract and avoid a second source of truth. |
| R-14 | P3 | Evaluate reprovisioning, persistence inventory, impermanence, tmpfs-root, and global `noexec` as a separate recovery/state design | Recovery / Storage | Later | In progress | Inventory and synthetic baseline tested; objectives and physical recovery remain | R-12 rollback/provenance and R-13 compatibility evidence for rollout; inventory can start | Added a source-derived persistence manifest, distinct OS-loss/pool-loss outcomes and staged public-only UEFI/data-disk, tmpfs, noexec and ZFS acceptance design. KVM CI passed the public UEFI/two-disk fixture for OS replacement, retained state and checksum-gated staged restore with missing/corrupt-state denial, identity/metadata preservation and subsequent writes. Select RPO/RTO, recovery ownership, authorized topology and next lab scope; R-12/R-13 still gate physical migration | [Blizzard hardware](../hosts/blizzard/hardware-configuration.nix), [boot](../hosts/blizzard/boot.nix), [storage](../hosts/blizzard/storage/), [Avalanche example](../hosts/avalanche/disko.nix), [VM base](../vms/base.nix) | [Persistence manifest and decisions](persistence-recovery-design.md), [Blizzard handoff](2026-08-14-blizzard-paranoid-nixos-handoff.md), [provisioning tutorial](tutorial-provision-host.md), [impermanence](https://github.com/nix-community/impermanence), [nixos-anywhere](https://github.com/nix-community/nixos-anywhere) |
| R-11 | P3 | Design a separate OAuth2 Proxy and Traefik ForwardAuth gateway project | Edge / Identity | Next | Shaping | Design prepared; pilot decision and disposable implementation remain | Operator pilot/source/session decisions; R-05 recovery before runtime pilot | Standalone threat model and route/provider/header/session/recovery contracts are prepared. Review the proposed Tailnet-dashboard pilot and 15-minute revocation bound; implement only after consumer and bypass inventories. Native OIDC remains separate | [Traefik host](../hosts/blizzard/security/traefik.nix), [publication adapter](../modules/virtualisation/microvm-base.nix) | [Gateway design, acceptance and open decisions](auth-gateway-design.md), [deferred scope](pocket-id-migration-plan.md#deferred-gateway-strategy) |

## Archive

| Date | Initiative | Final status | Reason or outcome | Links |
| --- | --- | --- | --- | --- |
| 2026-12-05 | R-08 — Close architecture drift and validation gaps | Done | Public physical-host inventory, bidirectional VM registry/output validation with the embedded FlareSolverr reservation, role/workflow fixtures and architecture documentation were accepted. Exact head `86ac08692d881fc7c83a3fbff1b34dea60e3ee53` passed all CI workflows and PR #7431 merged as `6e802366a`; this source-only initiative has no runtime deployment gate | [Accepted PR #7431](https://github.com/telometto/nix-config/pull/7431), [passing Flake Check](https://github.com/telometto/nix-config/actions/runs/47454786308), [inventory](../lib/physical-hosts.json) |
| 2026-10-12 | R-03 — Harden the Matrix baseline before adding OIDC | Done | Runtime acceptance completed on recorded operator evidence, including security boundaries, recovery, QR login, secret rotation, alert delivery, client-IP correction, and SMTP-loss/restoration. The operator explicitly approved closure and waived the remaining seven-day post-acceptance observation, citing longstanding trouble-free operation and Matrix's low priority. The planned interval was not completed. Matrix offsite backup/restore is optional under R-04 | [Matrix acceptance and closure](matrix-hardening-plan.md#baseline-closure-decision), [security sequence](security-roadmap-implementation-order.md) |
| 2026-08-22 | R-01 — Complete and keep auditable the host-owned MicroVM network-policy rollout | Done | The approved audit gate and shortened-window exception were recorded, verified service and WireGuard paths passed, and Blizzard is running the host-owned policy in `enforce`. The finalized post-enforce audit closed the seven-day observation with zero spoof, unknown-tap, gateway-bypass, routed-lateral, or audit-mode accepts; nonzero invalid, multicast, and undeclared-lateral counters were expected enforced drops. Future policy changes retain the declarative `audit` rollback and evidence-review gate. | [Final enforce audit](2026-08-18-blizzard-microvm-enforce-audit.md), [deployment audit](deployment-audit-2026-08-08-microvm-networking.md), [network-policy ADR](adr/0002-enforce-host-owned-microvm-network-policy.md) |
