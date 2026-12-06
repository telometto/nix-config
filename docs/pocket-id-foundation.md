# Pocket ID foundation and recovery decision (R-05)

Prepared 2026-12-05 against main `6e802366a2d3c721f819c03b61674fcd2d34734d`.
The public primary nixpkgs lock selects Pocket ID **2.19.3**. This refreshes
the source/package identity only; it does not identify a deployed version or
refresh every relying application's compatibility evidence.

## Existing foundation and the decision boundary

The [guest](../vms/pocket-id.nix) already enables Pocket ID, persists its
SQLite/uploads state, loads its encryption key through a runtime credential,
restricts ingress to Blizzard and rejects insecure non-loopback callbacks.
The [host](../hosts/blizzard/virtualisation/microvms.nix) selects the dedicated
guest/network and publishes `id` through the OIDC-provider policy. These are
source declarations, not health or recovery evidence.

Operations and the migration proposal describe different recovery models:

| Policy | Current source and operations | Mail-enabled migration proposal |
| --- | --- | --- |
| Signup | `ALLOW_USER_SIGNUPS = "withToken"`; expiring administrator-issued invitation tokens | Administrator-created users; disable all self-service/token signup |
| Ordinary user recovery | Administrator issues a one-time access link; root/CLI fallback | User requests a one-time access email and enrolls a replacement passkey |
| Email authority | Email is required account data; SMTP is intentionally absent | The mailbox becomes an explicit account-recovery authority |
| Service mail | No verification, recovery or login notification mail | Dedicated Proton sender/token and guest-local SMTP credential; failure alerting |
| Outage acceptance | Administrator-assisted access and independent administrator recovery | Existing passkeys work during SMTP outage; email recovery resumes after restoration |

Token invitations are restricted signup, not open public registration. Neither
an email field nor token signup proves mail verification or delivery. The
mail workflow in the [migration plan](pocket-id-migration-plan.md#pocket-id-prerequisites-and-user-workflow)
is a proposal pending this choice, not a description of the deployed/source
operating model.

**Question awaiting the operator:** should the accepted R-05 foundation retain
SMTP-free invitations and administrator-assisted recovery, or adopt the
mail-enabled, administrator-created-user model? Existing source remains as-is
while this decision is unanswered. No sender, token, client, signup setting,
private secret or provider operation is created by this work.

If the SMTP-free model is chosen, explicitly revise the proposed mail-only
R-05/R-06 gates before a cutover; do not silently waive them. If the mail model
is chosen, add guest-local runtime SMTP wiring, signup policy and alerting in
that reviewed source change, then separately provision and prove real mail
and outage/recovery behavior. A shared SMTP VM is unnecessary.

## Recovery gates common to either choice

| Gate | Required evidence | Recorded status |
| --- | --- | --- |
| Source identity | Commit, lock hash, output attribute, package and observed target generation | Source/package identity refreshed; target unverified |
| Independent admin access | Two independently usable administrator passkeys and tested login after signing out | Not recorded in this change |
| Administrator-assisted fallback | Exercise one-time-access/root/CLI recovery using the exact packaged CLI | Not recorded; command availability is not successful recovery |
| Complete recovery material | Application state, matching encryption key, persistent SSH/SOPS identity, approved access to independent copies | Declarations exist; independent recoverability unverified |
| Consistent snapshot | Fresh snapshot of the exact Pocket ID state/identity boundary, without rollback of unrelated guests | Sanoid source exists; snapshot success and scope unverified |
| Additional logical export | Packaged export, integrity check and encrypted copy outside the live image | Experimental capability; no archive accessed or created here |
| Isolated restore | Empty staging, isolation before boot, restore of matching state and keys | Not performed |
| Restored acceptance | Health/discovery, administrator login and one permitted non-admin relying-client login | Not performed |
| Selected user workflow | Invitation/admin recovery or approved email signup/recovery/outage tests | Blocked on the policy decision |

Keep the [operations runbook](pocket-id.md#backup-and-recovery) as the command
source. Logical export/import is experimental and supplements the snapshot;
an export inside the live image is not independent recovery. Recover the
application encryption key together with compatible database/uploads and the
guest identity needed for SOPS. A snapshot declaration does not establish a
usable snapshot, off-host protection or independence from host/pool loss.

For a real restore rehearsal, first disable production publication, outbound
mail, federation/provider side effects and unintended relying-client contact.
WebAuthn recovery must account for the original RP ID and HTTPS origin:
an unrelated test hostname cannot prove existing passkeys work. Use an isolated
client/name-resolution arrangement reviewed by the operator, without changing
public DNS or letting a restored identity service replace production. Test
with the chosen recovery workflow and record exactly what was restored.

No actual private input, key, export, recovery bundle, service, provider or
user account was inspected or changed for this preparation.

## Restricted acceptance receipt

Keep the real receipt and evidence outside the public repository. Record
identifiers and outcomes in a redacted review summary, without account lists,
tokens, encryption keys, passkey recovery material or archive contents:

| Field | Value to record during authorized acceptance |
| --- | --- |
| Policy decision and approval | Chosen model, reviewer, date and reference |
| Target and source | Guest/host, exact source/lock, package, generation/current/booted identities |
| Administrator recovery | Independent-key tests, fallback result and redacted evidence references |
| Snapshot/export | Exact scope and identifiers, integrity result and independently retained copy |
| Restore | Empty staging identity, isolation proof, matching material, duration and manual steps |
| Post-restore checks | Health/discovery/admin and permitted non-admin client outcomes |
| Mail, if selected | Initial access, recovery, SMTP failure/restoration and passkey continuity outcomes |
| Evidence retention | Owner, restricted location, checksums and retention/rehearsal date |
| Result | Passed, failed or incomplete, with the unresolved gate named |

R-03 is already Done. Optional R-04 does not block this foundation. R-06 can
prepare consuming configuration independently, but new runtime clients and
cutovers remain blocked until the policy and foundation acceptance are
settled. This document does not close those gates or change existing Immich
acceptance.
