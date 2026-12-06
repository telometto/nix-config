# Security roadmap implementation order

> Last reviewed: 2026-12-05

This document defines the implementation and pull-request order for the
MicroVM network hardening, Matrix hardening, service-mail, backup, and Pocket ID
OIDC work. It is an execution index for the more detailed plans; it does not
replace their acceptance gates or authorize a deployment, provider change,
secret change, or merge.

## Resume here

| Field | Value |
|---|---|
| Portfolio review source | `main` at `ba644bb5208cc2d8bc763dd85cc5d4df6318a327` on 2026-12-04; source/test-contract review, not new runtime acceptance |
| R-08 closure | Accepted 2026-12-05: exact-revision CI/review passed and PR #7431 merged as `6e802366a`; public inventory/role/registry/workflow source work is Done |
| Current implementation branch | `main` (PRs #6499, #6577, #6581, and #6582 are merged) |
| Current priority | P1: R-02 retention/HTTP/audit acceptance, R-07 source scope, R-09 deployment-record contract, then R-12 controlled deployment and R-13 baseline acceptance |
| Next runtime branch | Create a separate branch from current `main` for the selected approved follow-up; optional Matrix backup work is not a prerequisite |
| PR evidence | Historical table: 2026-08-13. Follow-up #7228, #7298 and #5894 observations: 2026-12-04; refresh before reuse |
| Planning status | R-03 remains Done with its explicit observation waiver. R-08 is Done after CI/review and accepted merge; R-05 is Shaping pending recovery-policy reconciliation; R-06 cutovers remain blocked on R-05; R-15 is source-enabled with acceptance unverified |

Use the [project roadmap](roadmap.md#active-initiatives) for the remaining active
entries, relative effort and dependencies. R-08 now implements the public
host inventory, role/registry regressions and workflow fixtures, including the
prepared documentation cleanup. Its CI/review and accepted merge closed R-08;
R-09's small record contract remains a low-effort foundational start. R-07 now has disabled host guard preparation and an [access decision matrix](host-ingress.md); host/forward policy is unchanged. R-13 policy/test preparation can start
before their controlled-rollout dependencies pass. Preserve R-12's
post-cutover auto-upgrade and rollback-retention gates when reconciling draft
work.

R-02's [HTTP detection and client-attribution source work](crowdsec-http-detection.md)
can proceed independently of the closed Matrix baseline. Message-only
acquisition, tunnel-only proxy trust, and a focused flake regression check are
implemented. The [append-only archive](security-log-archive.md) is also
implemented but disabled pending capacity, provider restrictions, independent
recovery and notification acceptance. Live HTTP attribution/remediation and
execution telemetry acceptance remain incomplete; disabled capture preparation
is described below.
Because Traefik/CrowdSec is shared with Matrix, coordinate any eventual edge
deployment and rerun affected Matrix checks after a material change.

R-15's [production Matrix output](../vms/flake-microvms.nix) enables the
WhatsApp bridge. The [reconciled bridge runbook](matrix-whatsapp-bridge.md)
distinguishes this production override from the reusable module's default false.
Its registration gate is a Synapse startup dependency. Reconcile source,
runbook and recorded deployment state before another Matrix deployment; add
disposable systemd lifecycle/rotation coverage before live registration,
login, reconnect and recovery acceptance. This is a separate follow-up to the
closed baseline, and R-04 remains optional.

R-03 closure removes its baseline wait. Matrix backup/restore is a nice-to-have
under R-04 and does not block the bridge, Pocket ID foundation, or Matrix OIDC.
If backup work is pursued, provision and verify the repository and complete an
isolated restore before claiming recovery is proven. Bridge/OIDC activation,
provider changes, and secret changes still require their own authorization and
acceptance. Every runtime branch starts from `main` after its required
predecessor has passed its applicable gate and merged.

Execution telemetry preparation is now implemented behind the disabled
`sys.security.executionAudit` opt-in. See [coverage, raw-argument privacy and
loss acceptance](execution-audit.md). Neither raw-audit retention nor the
archive capacity budget is approved by these synthetic checks.

## How to use the planning documents

The documents are not one completely linear checklist. Two drive execution and
two supply contracts and compatibility evidence:

| Document | Role |
|---|---|
| [Matrix hardening plan](matrix-hardening-plan.md) | Accepted baseline and R-03 closure record; work package B is optional and work package C follows Pocket ID's own gates |
| [Service mail architecture](service-mail-architecture.md) | Cross-cutting mail and provider contract used by the Matrix baseline, Pocket ID foundation, and any later Paperless activation |
| [Pocket ID migration plan](pocket-id-migration-plan.md) | Primary execution plan after the closed Matrix baseline; retain Pocket ID recovery gates and the service order |
| [Pocket ID service support](pocket-id-service-support.md) | Compatibility and scope reference; refresh it before OIDC implementation rather than treating it as a deployment checklist |

## Runtime implementation sequence

### 1. Preserve the MicroVM network-hardening gate

PR [#6499](https://github.com/telometto/nix-config/pull/6499) is merged. Keep
its live audit, enforcement, and follow-up evidence attached to any later
network-policy change; do not silently broaden the approved exception set.

The Matrix baseline was allowed to proceed only after this prerequisite merge.

The finalized post-enforce observation and root-counter snapshot are recorded
in the [Blizzard MicroVM enforce-mode audit](2026-08-18-blizzard-microvm-enforce-audit.md).
The older deployment audit remains the historical rollout and approval record.

### 2. Retain the completed Matrix baseline

The source implementation is merged through PRs
[#6577](https://github.com/telometto/nix-config/pull/6577),
[#6581](https://github.com/telometto/nix-config/pull/6581), and
[#6582](https://github.com/telometto/nix-config/pull/6582). Follow work package A
in the [Matrix hardening plan](matrix-hardening-plan.md#work-package-a-matrix-baseline-hardening).

The merged baseline owns:

- the managed public path and removal of raw TCP publication;
- Nginx, Synapse, and MAS listener and trusted-proxy restrictions;
- public Synapse Admin API denial and route-specific CORS;
- closed MAS password registration with retained existing password login;
- enabled and tested MAS password recovery;
- a Matrix-specific Proton SMTP token, MAS as the sole Matrix sender, and
  removal of Synapse SMTP configuration;
- measured systemd hardening and sandboxing for the MAS service, MAS database
  helper, and both Matrix runtime-secret generator units, with explicit secret
  read/write paths;
- the reusable public blackbox-probe interface, with Matrix as its first and
  only target;
- the shared availability dashboard and sustained Pushover alerts;

Use the [service mail architecture](service-mail-architecture.md) for the
address, token, provider, and credential-lifecycle requirements. It does not
require a central SMTP relay VM: each sending service submits directly to
Proton with a service-specific token.

The PR merges establish source and evaluation evidence, not deployment
acceptance. The operator completed the live baseline acceptance, including
runtime secret rotation, the client-IP correction retest, and SMTP-loss/restoration,
by 2026-10-12. The operator then explicitly approved R-03 closure and waived
the remaining seven-day baseline observation, citing longstanding stable
operation and Matrix's low priority. See the
[closure decision](matrix-hardening-plan.md#baseline-closure-decision).
The planned interval was not completed. Later runtime changes retain their
own acceptance and authorization requirements.

### 3. Optional reusable MicroVM offsite backup

R-04 is Someday / Candidate by operator decision on 2026-10-12. If it becomes
a priority, create a separate backup branch from updated `main` and follow
work package B in the
[Matrix hardening plan](matrix-hardening-plan.md#work-package-b-reusable-microvm-offsite-backup).

As currently designed, this is one cohesive PR that:

- extracts the duplicated Immich and Matrix Borg/ZFS lifecycle into a reusable
  module; both jobs and the Matrix runbook already exist;
- proves that generated jobs preserve image-selection differences, separate
  repositories/credentials and restart-before-upload behavior;
- adds failure, interruption and cleanup coverage;
- verifies repository restrictions, independent recovery credentials and the
  first accepted Matrix archive;
- completes a full isolated Matrix restore rehearsal.

If implementation reveals that this is too large to review safely, it may be
split into a module-and-Immich PR followed by a Matrix-caller PR. The second PR
must then be based on the merged first PR, and the full restore remains the
completion gate.

### 4. Establish the Pocket ID foundation

The [R-05 decision record and common acceptance receipt](pocket-id-foundation.md)
now name the exact unresolved policy and recovery evidence. Continue independent
configuration work while that decision is pending; do not create runtime
clients or select mail/signup policy implicitly.

R-03 is closed and optional Matrix backup work does not block this foundation.
R-05 is now Shaping: [Pocket ID operations](pocket-id.md#onboard-users)
intentionally documents SMTP-free, administrator-assisted recovery and token
invitations, while the migration plan requires a mail-enabled recovery/signup
model. Token invitations are restricted signup, not unrestricted public
registration. Resolve and document that policy discrepancy before marking the
foundation Ready or implementing new mail/provider wiring. This review selects
neither model and waives no recovery gate. The mail-enabled checklist below
records the existing proposed contract and must be reconciled with that
decision before execution.

Create `security/pocket-id-foundation` from updated `main` when implementation
is selected. Before adding a new relying service:

1. Refresh both Pocket ID documents, their repository anchors, pinned-version
   evidence, and support-report digest.
1. Revalidate the existing Immich deployment. An operational revalidation does
   not need a PR unless it requires a configuration change.
1. Configure Pocket ID with its own Proton address, SMTP token, and runtime
   SOPS secret.
1. Prove real initial-access and recovery mail delivery.
1. Register two independent administrator passkeys.
1. Exercise root or CLI recovery.
1. Complete the required off-VM snapshot, logical export, restore rehearsal,
   and post-restore identity-provider checks.

Provider-side addresses and tokens are external operations. Secret values
belong in the private `nix-secrets` flake and may require a coordinated private
branch or PR; they never belong in this repository.

### 5. Migrate one OIDC service at a time

Follow the [Pocket ID migration plan](pocket-id-migration-plan.md#rollout-protocol)
in this order:

| Order | Suggested branch | Runtime change |
|---|---|---|
| 1 | No branch unless required | Revalidate Immich |
| 2 | `security/oidc-grafana-blizzard` | Migrate Grafana on Blizzard |
| 3 | `security/oidc-grafana-snowfall` | Migrate Grafana on Snowfall |
| 4 | `security/oidc-gitea` | Migrate Gitea with authenticated account linking |
| 5 | `security/oidc-matrix` | Add Pocket ID as the MAS upstream provider last |

For every activated service:

1. Start from `main` after the preceding service PR has passed its gate and
   merged.
1. Prepare and build the service configuration and runtime secret interface.
1. Create the dedicated Pocket ID client, exact callbacks, admission group,
   and secret only when activation is approved.
1. Deploy with the existing recovery login retained.
1. Test browser, native-client, negative-access, recovery, rollback, and
   relevant machine-integration paths.
1. Observe seven consecutive clean days and restart the clock after a material
   authentication change.
1. Exercise rollback, update the migration record, and merge before starting
   the next service.

Refresh the stale support-report digest, version evidence and current guest
interfaces before preparing configuration. In particular, Actual now consumes
its native guest settings rather than the older service wrapper described in
the plan. Do not combine all service migrations on one branch. Password removal
is also not part of these migration PRs; any recommended password removal
requires fresh evidence, explicit approval, and its own service-specific
hardening PR.

## Pull-request snapshot

This is a dated decision aid, not a permanent status board. Refresh GitHub
metadata before acting.

### Follow-up observations on 2026-12-04

| PR | Observed state | Reuse boundary |
| --- | --- | --- |
| [#7228 — security boundaries](https://github.com/telometto/nix-config/pull/7228) | Open, draft, unmerged | Reconcile its NFS, image, builder/store and Paperless work with current library/upstream changes and the accepted deployment gates; source fixes are not private evaluation or live acceptance |
| [#7298 — architecture documentation](https://github.com/telometto/nix-config/pull/7298) | Open, unmerged | Prepared documentation was reused in accepted R-08 PR #7431; registry, role and host-discovery regressions are now implemented. Review any remaining independent scope separately |
| [#5894 — KubeVirt base](https://github.com/telometto/nix-config/pull/5894) | Open, draft, unmerged | A separate platform decision; consider overlap before R-16 guest-flake extraction, without treating this draft as deployed infrastructure |

### Historical snapshot on 2026-08-13

The following states and pending-baseline notes are historical. R-03's later
closure record above supersedes their baseline acceptance reminders.

| PR | State on 2026-08-13 | Roadmap decision |
|---|---|---|
| [#6499 — MicroVM network hardening](https://github.com/telometto/nix-config/pull/6499) | Merged | Prerequisite completed; retain the live audit and enforcement evidence for later network changes |
| [#6577 — SMTP secret management](https://github.com/telometto/nix-config/pull/6577) | Merged | Matrix baseline secret contract is in `main`; live mail and recovery gates remain |
| [#6581 — service hardening and secret management](https://github.com/telometto/nix-config/pull/6581) | Merged | MAS, helper, and runtime-secret-generator sandboxing is in `main`; complete compatibility and rotation evidence |
| [#6582 — service availability monitoring](https://github.com/telometto/nix-config/pull/6582) | Merged | Public probe, dashboard, and alert configuration is in `main`; complete the forced-failure notification test |
| [#6498 — MeTube](https://github.com/telometto/nix-config/pull/6498) | Open | Keep its MicroVM and raw-port changes separate from the completed network-policy and Matrix gates; refresh before merging |
| [#6512 — lock update](https://github.com/telometto/nix-config/pull/6512) | Merged | Not a roadmap prerequisite |
| [#5894 — KubeVirt and Cilium](https://github.com/telometto/nix-config/pull/5894) | Open | Do not merge into this roadmap; it changes Blizzard networking and Traefik assumptions and needs a separate rebase and design review |
| [#5493 — zram](https://github.com/telometto/nix-config/pull/5493) | Open | Not a prerequisite; if revived, rebase and review its `vms/base.nix` and VM-registry changes after network hardening |

### MeTube decision point

PR #6498 remains separate because it adds an enabled MicroVM and raw port after
the network-policy and Matrix baselines were merged. Before merging it, rebase
onto current `main`, include the new VM in the host-owned policy review, and
repeat the relevant positive and negative reachability checks. Do not treat its
existing PR checks as evidence for the current baseline or observation gate.

The archived PR snapshot adds no prerequisite to the now-closed Matrix baseline.

## Pull-request boundaries

The completed Matrix baseline PR series is:

1. `security/microvm-networking-hardening` — PR #6499.
1. `security/matrix-baseline-hardening` — PR #6577.
1. `security/matrix-baseline-hardening-systemd` — PR #6581.
1. `security/matrix-baseline-hardening-blackbox` — PR #6582.

The remaining planned sequence is:

1. `security/pocket-id-foundation`.
1. `security/oidc-grafana-blizzard`.
1. `security/oidc-grafana-snowfall`.
1. `security/oidc-gitea`.
1. `security/oidc-matrix`.
1. Optional later password-removal PRs, one service at a time.

The following remain outside the critical path:

- Optional `security/microvm-offsite-backup` work under R-04, including Matrix
  offsite backup and an isolated restore rehearsal.
- A Paperless activation gets its own PR with a co-located, split-mode Proton
  Bridge, local-only listeners, default-deny ingestion rules, and manual review.
  There is no shared Bridge or SMTP VM.
- Configuration-ready wiring for disabled services may proceed independently,
  but must not create runtime Pocket ID clients, groups, or secrets.
- Additional blackbox targets may reuse the interface introduced by the Matrix
  baseline, but each later service addition should remain independently
  reviewable.
- The OAuth2 Proxy and Traefik `ForwardAuth` gateway is a later project, not
  part of the native-OIDC rollout.

## Planning-document branch hygiene

The planning files and documentation-index changes are independent of the
runtime PRs and may merge from a documentation branch based on current `main`.
They change no runtime state and must not be used as evidence of new live
tests. The R-03 closure record distinguishes accepted runtime checks from the
explicitly waived baseline observation.

Documentation may merge independently because it changes no runtime state.
Runtime implementation must retain the dependency and observation order above.

R-12 source preparation now builds on [the merged R-09 contract](controlled-deployment.md): a
pinned deploy-rs declaration, explicit CI and target-free prepared receipts.
Disposable sudo/health/rollback/console and final receipt acceptance remain;
Blizzard auto-upgrade is unchanged until a separately approved cutover.

R-13 now implements the [custom downloader sandbox and authority inventory](downloader-hardening.md). Existing state/media and accepted admin exceptions remain. The full disposable KVM fixture passed in CI; real helper/storage/VPN compatibility, AppArmor evidence and controlled rollout are still required.

R-14 now has a [source persistence manifest and recovery design](persistence-recovery-design.md), plus a synthetic persistent-root baseline that passed all six recovery subtests in CI. Recovery objectives, authorized topology and the next public-only lab scope need selection; no installer, tmpfs/noexec policy or physical migration is implemented.

R-16 now has a [standalone guest deployment ownership/contract design](guest-deployment-contract.md). Platform, contract publication and external repository/access choices remain open. No extraction, independent flake or host/updater reference change is implemented.
