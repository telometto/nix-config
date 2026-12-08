# R-16 guest deployment ownership and extraction contract

Status: standalone design and decision record, 2026-12-05, against main
`6e802366a`. No external repository, flake, lock, host/guest reference or runtime
was changed. R-16 moves to Shaping; platform/ownership decisions precede broad
extraction. This document is not an implemented compatibility gate.

R-08's public host inventory, registry/output consistency and workflow/role
checks passed the exact source revision's CI and were accepted by merged
[PR #7431](https://github.com/telometto/nix-config/pull/7431). Preserve that single
inventory and the intentional embedded FlareSolverr reservation during R-16.

## What already exists

The public `nix-microvms` input owns reusable construction/infrastructure and
service profiles. Its library extraction is complete; it is not the proposed
personal guest deployment project. This repository still owns the
[guest factory](../vms/flake-microvms.nix), specialized service modules, private
variable interface, constants, registry and root guest outputs.

Guest-only updates already work through the documented
[VM-only update path](../vms/README.md#vm-only-updates). R-16's benefit would be
independent deployment ownership and dependency pins, not the basic ability to
update one guest without rebuilding Blizzard.

The [host adapter](../hosts/blizzard/virtualisation/microvms.nix) currently
sets `flake=self` and a default updater reference to this repository. The
[installer](../lib/microvm-install-services.nix) resolves the declared runner,
atomically records the update reference and preserves a manually selected runner
through a guest restart. A later host switch/rollback can reconcile the runner
back to its host-pinned declaration. **Changing only updateFlake does not move
host installation or reconciliation to the new guest project.**

## Ownership proposal

| Owner | Responsibility | Boundary to preserve |
| --- | --- | --- |
| Host deployment | Physical hosts, guest selection/resources, orchestration, ingress/forwarding/publication, network policy, backup scheduling and host monitoring | No guest package update may silently change admitted identities, state locations or host policy |
| One public deployment contract | Canonical identity/network/resource/state interface, version and content digest | Derive from one authority; never copy registry/constants between projects |
| Reusable nix-microvms library | Generic infrastructure and reusable profiles | Remains separate from personal service ownership and private inputs |
| Personal guest deployment | Existing guest output names, specialized service config, its reviewed lock graph and private input interface | References the shared contract at a compatible revision; exports actual guest/state requirements for validation |
| Private identity/recovery owners | Approved VARS/SOPS/SSH interface and independent recovery | No values, credentials or encrypted bundles enter the public contract, new public repo or receipts |

Use a separately addressable public contract input/artifact so both deployment
projects can consume the same version without importing the entire host flake.
A generated, checksummed contract archive or contract-only flake are possible
publication mechanisms; ownership/location is an operator decision. Importing
the full host flake into a guest project that the host itself imports creates
an avoidable dependency cycle. A public source-only (`flake=false`) artifact
can avoid flake-input evaluation, but still needs a pinned dependency closure
and a compatibility gate; it is not already implemented here.

## Minimum contract to accept before extraction

| Contract area | Required fields and present source |
| --- | --- |
| Version/provenance | Schema version, contract source revision/digest, guest source and lock identity; host's expected contract revision |
| Guest identity | Name/output name, enabled/reserved distinction, CID, MAC, tap, IP/prefix/gateway/DNS from [registry](../vms/vm-registry.nix) and [network defaults](../vms/microvm-network-defaults.nix). FlareSolverr stays reserved/embedded without a standalone output |
| Resources/runtime | Host-owned memory/vCPU budget, hypervisor, bridge/uplink/virtiofs interface and runner requirements |
| Publication/network | Primary/secondary service ports, dedicated bridges, VPN return conventions and required private peers. Host owns authorization/publication and validates the guest requirements |
| State | All image filenames, guest mountpoints, host state roots, share source/mount/tag/protocol/read-only policy, identity volume, UID/GID and application/database consistency sets |
| Recovery/lifecycle | Declared/current/booted runner identity, updater reference, restart policy, secret/mount ordering, rollback/data-format compatibility and retained recovery evidence |
| Dependencies/secrets interface | Required module/helper/overlay/input closure and VARS/SOPS interface shape only; no secret material or proof of private resolution inferred from shape |

Image and share state is not fully centralized in the registry. Relevant
sources include [guest baseline](../vms/base.nix),
[local adapter](../vms/mkMicrovmConfig.nix),
[media share](../vms/media-storage.nix),
[Immich inventory](../vms/immich-storage.nix),
[Matrix inventory](../vms/matrix-storage.nix) and other specialized guests.
Extracting identity fields alone is not a complete state/compatibility contract.

Matching contract version/digest is necessary, not sufficient for safe updates.
A package upgrade can migrate a database without changing any address or image
name. Require workload migration/backup/health evidence and data rollback
policy in addition to structural comparison. Reject unknown contract versions,
missing fields and host/guest identity/state disagreement before an update is
allowed; do not silently default them to compatibility.

## Dependency closure and migration sequence

1. Decide the added value and platform direction. The separately verified open
   [draft KubeVirt base #5894](https://github.com/telometto/nix-config/pull/5894),
   head `c51a5a40937a0ce8d7c4cc2a833cddf7ab70ca33` on 2026-12-05, preserves
   production MicroVMs and does not complete R-16. Contract/identity/state work
   is useful for either direction; do not assume the platform is chosen.
1. Select the contract owner/publication and personal guest repository owner,
   name, visibility, approval and CI/private-input access. No repository or
   credential grant has been created for this proposal.
1. Produce the canonical contract from owning declarations, including actual
   volume/share requirements, and add shape, bidirectional inventory and
   compatibility rejection tests. Preserve R-08's reservation/consistency tests.
1. Make the guest deployment self-contained: own locked nixpkgs, MicroVM,
   nix-microvms, SOPS, Quadlet and required overlays; move or publish all imported
   service/helper files and public constants. Moving vms alone is insufficient.
   Keep host wrappers still used by physical hosts and avoid duplicate owners.
1. Export the same guest names and contract at an immutable revision. Update
   host consumers explicitly: orchestration, network/publication, monitoring,
   backup inventories and any temporary root re-exports. Change host `flake`
   and updater reference together; remove old imports only after parity checks.
1. Prove external resolution/private authentication on a public-only disposable
   target with synthetic identity and persistent data. Record selected guest,
   source/lock/contract, declared/current/booted runners and data compatibility
   using [R-09 provenance work #7433](https://github.com/telometto/nix-config/pull/7433).
1. Exercise an external guest-only update, rejected incompatible/unknown contract,
   unreachable/private input failure, missing data, interrupted selection,
   restart, host switch to its pinned revision, host rollback and guest rollback.
   Prove state/SSH identity and shared data permissions survive; capture failures
   without substituting an empty state or claiming data downgrade safety.
1. Accept operator-visible host/manual-update reconciliation and recovery, then
   schedule a separately authorized production change through R-12. This design
   changes no production source, lock, selection or automatic update behavior.

## Existing evidence and limits

The [lifecycle fixture](../tests/microvm-lifecycle.nix) already boots guests and
tests host generation changes, atomic references, fallback and restart opt-out.
It simulates the manual runner-selection boundary instead of fetching an
independent guest flake. It does not prove a new repository, private credentials,
external update or independent dependency changes. R-08's checks establish the
current inventory, not cross-project compatibility.

Validation for this PR is public source/PR/link review, Markdown formatting and
diff checks. No new fixture, contract export or extractor was implemented, and
no private input, actual identity/state, other working repository, remote host
or deployment was accessed. Further code follows the ownership/platform choice
and remains a separately reviewable implementation slice.

## Questions for `codex/r16-guest-deployment-contract`

| Decision | Answer needed |
| --- | --- |
| Added value/platform | Continue with a separate personal MicroVM deployment project, or prioritize the KubeVirt direction while retaining reusable identity/state contracts? |
| Contract authority | Who owns the canonical public contract and where should a pinned, cycle-free artifact be published? |
| Repository/access | Owner/name/visibility and permitted CI/private-input access for the guest deployment project; no external creation is implied |
| Update authority | Who may approve guest-only updates and lock changes, and when should host reconciliation replace a newer manually selected runner? |
| Compatibility/recovery | Required state/schema/health evidence, rollback retention and disposable target/acceptance window |

These are soft gates for broad extraction. The design can be reviewed now and
does not require guessing names, granting access or changing the current host.
