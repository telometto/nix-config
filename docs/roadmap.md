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
lowest-effort starts are R-08's documentation/regression checks and R-09's
deployment-record contract. Reconcile R-15's enabled source with its runbook
before another Matrix deployment.

The 2026-12-04 review covered all 14 active entries against main revision
`ba644bb5208cc2d8bc763dd85cc5d4df6318a327`, using owning source, test contracts,
and dated public PR metadata. Source enablement and fixture results do not
establish deployment, live health, recovery, or current CI success. Detailed
plans still need their pinned-version evidence and recorded acceptance
refreshed before execution. The referenced August 13 intrusion audit is absent
from this checkout; use the available handoff and finalized audit links below.

R-08 implementation progress was refreshed on 2026-12-05. Its source and public
fixtures are implemented; CI and review remain before closure.

| ID | Priority | Initiative / desired outcome | Area | Horizon | Status | Remaining effort | Depends on | Findings and next action | Relevant paths | Planning details |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| R-02 | P1 | Restore forensic HTTP detection and client attribution, with durable security-log retention | Observability / Security | Now | In progress | Medium engineering; substantial acceptance | Archive provisioning, capacity, provider restrictions, independent recovery and notifications | HTTP fixes and the disabled archive exist. Added disabled native auditd execution metadata, bounded argument filtering, kernel/dispatcher loss status, Alloy and archive ingestion with public failure fixtures. The kernel fixture passed normal capture/redaction, queue/peak and zero-loss assertions in CI. Added bounded plugin-backpressure/recovery, kernel-rate/backlog loss and incomplete-status fault cases, pending KVM CI. Decide raw-argument retention and finish kernel/journal pressure, loss/absence alerts, measured capacity/provider/recovery/live HTTP gates before passing evidence to R-13 | [crowdsec.nix](../hosts/blizzard/security/crowdsec.nix), [archive module](../modules/services/security-log-archive.nix), [archive implementation](../packages/security-log-archive/), [HTTP check](../tests/crowdsec-http.nix) | [Execution telemetry and decisions](execution-audit.md), [Archive operations and gates](security-log-archive.md), [HTTP acceptance](crowdsec-http-detection.md), [Blizzard handoff](2026-08-14-blizzard-paranoid-nixos-handoff.md) |
| R-07 | P1 | Scope host service exposure to intended interfaces and sources, with IPv4/IPv6 parity | Networking / Security | Next | Shaping | Medium | Explicit LAN/Tailscale access contract; R-12 for controlled rollout | Broad host openings and VM forwards remain. Define allowed sources and IPv6 decisions; reconcile draft #7228's NFS/service guards; test host INPUT and forwarded VM paths separately, including Tailscale ordering and denied paths | [Blizzard networking](../hosts/blizzard/networking.nix), [storage services](../hosts/blizzard/storage/), [VM forwards](../hosts/blizzard/virtualisation/microvms.nix), [subtitle helpers](../containers/subtitle-stack.nix) | [Blizzard handoff](2026-08-14-blizzard-paranoid-nixos-handoff.md), [draft #7228](https://github.com/telometto/nix-config/pull/7228), [network-policy ADR](adr/0002-enforce-host-owned-microvm-network-policy.md) |
| R-09 | P1 | Make container and deployment provenance reviewable | Supply chain / Operations | Next | Shaping | Small contract; medium image rollout | Agreement on the deployment-record contract | Define source/lock/deployer/closure/generation, measured health, retained rollback and evidence records first to unblock R-12. Reconcile #7228's digest pins; cover remaining Nominatim, generated Trigger images, overrides and update policy | [containers](../containers/), [browser helper](../lib/linuxserver-browser.nix), [Trigger Compose](../modules/services/trigger.nix), [CI workflows](../.github/workflows/) | [Blizzard handoff](2026-08-14-blizzard-paranoid-nixos-handoff.md), [draft #7228](https://github.com/telometto/nix-config/pull/7228), [final enforce audit](2026-08-18-blizzard-microvm-enforce-audit.md) |
| R-12 | P1 | Establish Snowfall-controlled, flake-native Blizzard deployment with reviewable provenance | Supply chain / Operations | Next | Shaping | Medium engineering; substantial acceptance | R-09 record contract; R-07 management-access requirements | No controlled deployment output exists. Pin `deploy-rs`, reference the existing Blizzard configuration and add explicit deploy checks to CI. Prove passworded sudo, health, provenance, GC-safe rollback generations and console recovery on a disposable target; disable Blizzard auto-upgrade only after accepted controlled cutover | [flake.nix](../flake.nix), [auto-upgrade module](../modules/services/auto-upgrade.nix), [GC policy](../modules/core/nix.nix), [CI evaluator](../.github/scripts/evaluate-flake-outputs.sh) | [Blizzard handoff](2026-08-14-blizzard-paranoid-nixos-handoff.md), [CI reference](reference-ci.md), [deploy-rs](https://github.com/serokell/deploy-rs) |
| R-13 | P1 | Establish a host/VM paranoid baseline with service-specific exceptions and explicit admin exposure | Security / Operations | Next | Shaping | Medium; several bounded changes | R-02 telemetry, R-07 source scope and R-12 controlled rollout for acceptance | Existing SSH, VM and service controls are partial. Record Nix/SSH/sudo authority and exceptions; reconcile #7228 with the current library adapter; harden custom qBittorrent/SABnzbd units first and test effective sandbox/AppArmor behavior while preserving accepted wheel access and recovery | [security modules](../modules/security/), [Nix policy](../modules/core/nix.nix), [qBittorrent](../modules/services/qbittorrent.nix), [SABnzbd](../modules/services/sabnzbd.nix), [VM base](../vms/base.nix) | [Blizzard handoff](2026-08-14-blizzard-paranoid-nixos-handoff.md), [draft #7228](https://github.com/telometto/nix-config/pull/7228), [architecture reference](reference-architecture.md) |
| R-08 | P2 | Close architecture drift and validation gaps across VM registry, host roles, and CI discovery | Platform / CI | Now | In progress | Small; CI and review remain | CI and review; no runtime prerequisite | Implemented one public host inventory for flake/CI, bidirectional VM registry/output validation with the FlareSolverr reservation, role regressions and real workflow fixtures. Reused #7298's documentation cleanup; complete CI/full host evaluation and review before closure | [host inventory](../lib/physical-hosts.json), [host constructor](../lib/host-configurations.nix), [VM validator](../vms/validate-vm-outputs.nix), [public contracts](../tests/architecture-inventory.nix), [workflow fixtures](../tests/host_workflows.py), [role checks](../tests/role-defaults.nix) | [MicroVM inventory](../vms/README.md#inventory), [architecture risks](architecture-risks-and-improvements.md), [CI reference](reference-ci.md), [prepared documentation #7298](https://github.com/telometto/nix-config/pull/7298) |
| R-05 | P2 | Establish the Pocket ID foundation and prove recovery | Identity / Security | Later | Shaping | Medium; recovery rehearsal dominates | Reconcile SMTP/signup/recovery policy; R-03 (Done) | VM, isolation, runtime key, persistence and CLI tooling exist. Resolve intentional SMTP-free token invitations versus the mail-enabled migration plan before marking Ready; refresh pinned evidence and prove the selected recovery flows, independent admin passkeys, export, snapshot and isolated restore | [Pocket ID guest](../vms/pocket-id.nix), [host selection](../hosts/blizzard/virtualisation/microvms.nix), [SOPS declarations](../modules/core/sops.nix) | [Pocket ID migration plan](pocket-id-migration-plan.md), [Pocket ID operations](pocket-id.md), [implementation order](security-roadmap-implementation-order.md#4-establish-the-pocket-id-foundation) |
| R-15 | P2 | Add `mautrix-whatsapp` as a durable, narrowly scoped Matrix appservice without a public bridge endpoint | Matrix / Integration | Next | In progress | Small source/runbook work; medium lifecycle acceptance | R-03 (Done); private provisioning and live bridge acceptance | Production output enables the bridge, contrary to the runbook; its registration gate is a Synapse startup dependency. Reconcile deployment state and docs before the next Matrix deployment, add disposable systemd lifecycle/rotation coverage, then prove registration, QR login, encrypted/media traffic, reconnect and recovery. R-04 remains optional | [production output](../vms/flake-microvms.nix), [bridge module](../vms/matrix-whatsapp.nix), [state inventory](../vms/matrix-storage.nix), [bridge check](../tests/matrix-whatsapp-bridge.nix) | [Bridge design and acceptance](matrix-whatsapp-bridge.md), [implementation order](security-roadmap-implementation-order.md), [mautrix/whatsapp](https://github.com/mautrix/whatsapp) |
| R-06 | P2 | Migrate enabled services to Pocket ID OIDC one service at a time | Identity / Services | Later | Blocked | High overall; staged cutovers | R-05 for new runtime cutovers; configuration preparation can start | Immich is wired; Grafana, Gitea and MAS need consuming configuration and acceptance. Refresh stale support digest/versions and current guest interfaces, revalidate Immich, then migrate Grafana Blizzard, Grafana Snowfall, Gitea and MAS last with authenticated linking, recovery/rollback and seven clean days per cutover | [Immich](../vms/immich.nix), [Grafana interface](../modules/services/grafana.nix), [Gitea](../vms/gitea.nix), [Matrix/MAS](../vms/matrix-synapse.nix), [Actual guest](../vms/actual.nix) | [Pocket ID migration plan](pocket-id-migration-plan.md), [service support](pocket-id-service-support.md), [runtime order](security-roadmap-implementation-order.md#5-migrate-one-oidc-service-at-a-time) |
| R-04 | P3 | Optionally extract reusable MicroVM offsite backup and rehearse a Matrix restore | Backup / Reliability | Someday | Candidate | Medium | Operator prioritization, restricted repository access and isolated recovery environment | Both service jobs exist, but lifecycle hooks are duplicated and restore is unproven. If selected, extract without changing image-selection, credential-separation or restart-before-upload behavior; add failure/cleanup fixtures and complete isolated Matrix recovery. This does not block bridge or OIDC work | [Borg wrapper](../modules/services/borgbackup.nix), [existing jobs](../hosts/blizzard/services/backup.nix), [Matrix inventory](../vms/matrix-storage.nix), [Immich inventory](../vms/immich-storage.nix) | [Optional work package B](matrix-hardening-plan.md#work-package-b-reusable-microvm-offsite-backup), [Immich operations](immich-backup.md), [Matrix recovery](matrix-backup.md) |
| R-10 | P3 | Decide and, if approved, implement Paperless mail ingestion with a split-mode Proton Bridge boundary | Mail / Services | Someday | Candidate | Medium | Workflow decision and service-mail contract | Host/VM selection is disabled; co-location, persistence and basic sandboxing exist. Reconcile current upstream key/startup behavior and #7228's NFS work; implement verifiable loopback/split-mode checks, credential/rule handling, manual review and ingestion/rotation/recovery acceptance before activation | [Bridge module](../modules/services/protonmail-bridge.nix), [Paperless module](../modules/services/paperless.nix), [Paperless guest](../vms/paperless.nix), [NFS host](../hosts/blizzard/storage/nfs.nix) | [Service-mail architecture](service-mail-architecture.md), [implementation order](security-roadmap-implementation-order.md), [draft #7228](https://github.com/telometto/nix-config/pull/7228) |
| R-16 | P3 | Separate guest MicroVM configurations into an independently updatable flake | Platform / MicroVM | Later | Candidate | Medium | Platform/ownership decision and canonical host/guest dependency, identity and state contract | Guest-only updates and public library extraction already exist. Decide the added value alongside KubeVirt plans, make the guest deployment flake self-contained, consume it for both host `flake` and `updateFlake`, and prove external resolution, authentication, persistence and host/manual-update reconciliation | [guest assembly](../vms/flake-microvms.nix), [host adapter](../hosts/blizzard/virtualisation/microvms.nix), [registry](../vms/vm-registry.nix), [lifecycle check](../tests/microvm-lifecycle.nix) | [Existing VM-only updates](../vms/README.md#vm-only-updates), [draft KubeVirt base #5894](https://github.com/telometto/nix-config/pull/5894). Keep host orchestration/publication/network policy here; share one contract and avoid a second source of truth. |
| R-14 | P3 | Evaluate reprovisioning, persistence inventory, impermanence, tmpfs-root, and global `noexec` as a separate recovery/state design | Recovery / Storage | Later | Candidate | High overall; small inventory first | R-12 rollback/provenance and R-13 compatibility evidence for rollout; inventory can start | No Blizzard reinstall/persistence design exists. Inventory boot/trust, guest images, shared data and host/user state; prove OS reinstall and data restore on disposable disks before separate tmpfs-root/noexec variants. Snowfall Disko is dormant; Avalanche has an active example, not a Blizzard layout | [Blizzard hardware](../hosts/blizzard/hardware-configuration.nix), [boot](../hosts/blizzard/boot.nix), [storage](../hosts/blizzard/storage/), [Avalanche example](../hosts/avalanche/disko.nix), [VM base](../vms/base.nix) | [Blizzard handoff](2026-08-14-blizzard-paranoid-nixos-handoff.md), [provisioning tutorial](tutorial-provision-host.md), [impermanence](https://github.com/nix-community/impermanence), [nixos-anywhere](https://github.com/nix-community/nixos-anywhere) |
| R-11 | P3 | Design a separate OAuth2 Proxy and Traefik ForwardAuth gateway project | Edge / Identity | Someday | Candidate | Small design; medium/high rollout | Explicit browser-only pilot, provider/session/header and recovery contracts | No identity gateway exists; compatibility headers and CrowdSec are separate controls. Define route-specific authentication intent, bypass/session/recovery semantics and a disposable pilot before one-service rollout. R-06 is not a prerequisite for design; preserve native-client/API paths and backend credentials | [Traefik host](../hosts/blizzard/security/traefik.nix), [publication adapter](../modules/virtualisation/microvm-base.nix), [Traefik library](../lib/traefik.nix), [publication checks](../tests/microvm-publication.nix) | [Deferred gateway scope](pocket-id-migration-plan.md#deferred-gateway-strategy), [implementation order](security-roadmap-implementation-order.md) |

## Archive

| Date | Initiative | Final status | Reason or outcome | Links |
| --- | --- | --- | --- | --- |
| 2026-10-12 | R-03 — Harden the Matrix baseline before adding OIDC | Done | Runtime acceptance completed on recorded operator evidence, including security boundaries, recovery, QR login, secret rotation, alert delivery, client-IP correction, and SMTP-loss/restoration. The operator explicitly approved closure and waived the remaining seven-day post-acceptance observation, citing longstanding trouble-free operation and Matrix's low priority. The planned interval was not completed. Matrix offsite backup/restore is optional under R-04 | [Matrix acceptance and closure](matrix-hardening-plan.md#baseline-closure-decision), [security sequence](security-roadmap-implementation-order.md) |
| 2026-08-22 | R-01 — Complete and keep auditable the host-owned MicroVM network-policy rollout | Done | The approved audit gate and shortened-window exception were recorded, verified service and WireGuard paths passed, and Blizzard is running the host-owned policy in `enforce`. The finalized post-enforce audit closed the seven-day observation with zero spoof, unknown-tap, gateway-bypass, routed-lateral, or audit-mode accepts; nonzero invalid, multicast, and undeclared-lateral counters were expected enforced drops. Future policy changes retain the declarative `audit` rollback and evidence-review gate. | [Final enforce audit](2026-08-18-blizzard-microvm-enforce-audit.md), [deployment audit](deployment-audit-2026-08-08-microvm-networking.md), [network-policy ADR](adr/0002-enforce-host-owned-microvm-network-policy.md) |
