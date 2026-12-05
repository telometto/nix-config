# Paperless inbound-mail preparation (R-10)

Prepared 2026-12-05. Blizzard's host wrapper and Paperless VM selection remain
disabled. This work repairs source prerequisites; it creates no mail account,
rule, credential, provider session or enabled ingestion workflow. The public
primary packages are Paperless 3.5.1 and Proton Mail Bridge 3.27.1. Deployed
versions and existing private state were not inspected.

## Runtime key consistency

The wrapper previously put the pathname of `secretKeyFile` into
`PAPERLESS_SECRET_KEY`. That was not the file's contents. The current pinned
native NixOS module uses a shared environment-file interface for daemons,
its key-initialization gate, `paperless-manage` and exporter; keep those native
launchers rather than copying #7228's older web-launch override.

The wrapper now renders the value into one root-owned, group-readable runtime
environment file and passes that file through `services.paperless.environmentFile`.
The renderer precedes and is required by the native key gate and all four
application services, plus the exporter when enabled. The runtime directory
is preserved when application units stop so management/export commands retain
the same key. The existing VM SOPS key declaration restarts the ordered key
gates and application services on rotation. OCR/consumer private networking
is retained; the native task queue retains the network access needed for mail.

The key file can also be provisioned independently. The renderer requires the
SOPS installation service only when that service exists and supplies the
selected regular secret. SOPS activation-script mode, early user secrets and
independently provisioned files add no SOPS service dependency. For another
service that creates the key asynchronously, configure the renderer's
`after`/`requires` ordering against that provider.

The renderer accepts one nonempty UTF-8 line, with an optional final line
terminator. It escapes shell and systemd double-quoted metacharacters, writes
an atomic mode-0640 generation, and preserves the previous complete file on
invalid input. It never reads a secret at Nix evaluation time or prints its
value. The grammar follows the documented shared double-quote rules for
[systemd EnvironmentFile](https://www.freedesktop.org/software/systemd/man/latest/systemd.exec.html#EnvironmentFile=).
Public fixtures cover punctuation, Unicode, command-substitution attempts,
invalid/missing input and retained prior output. They use synthetic values.

**Key adoption remains an operator gate.** If any earlier Paperless deployment
used the native generated key, do not assume the separately declared SOPS
value matches it. Establish the effective key, compatible database and
recovery material through the normal private workflow before activation or
rotation. This source repair does not rotate a key or prove that existing
sessions/encrypted application state survive adoption. No generated key,
SOPS value, export or existing keychain was read here.

## Headless Bridge initialization

The initializer now creates a private GPG directory first, checks secret-key
presence rather than accepting a public key, and fails on GPG/pass errors.
An empty first-start state can create the existing unprotected local key and
initialize `pass`; repeated startup preserves that state. A nonempty keychain
with missing private-key material or a missing recipient marker fails closed
instead of being silently reinitialized. State and keychain directories use
mode 0700. The local key is not an independent recovery boundary: it shares
the persistent Bridge volume with the credentials it protects.
An existing recipient marker must match at least one available secret key;
an unrelated private key is insufficient. Multiple-recipient markers are
preserved, including pass-style recipient comments and surrounding whitespace.
This metadata check does not prove decryption or complete recovery.

Synthetic external-action fixtures verify initialization/idempotency, GPG and
generation failure, and preservation of nonempty/unrecognized keychains.
They do not generate a real account key or establish that an existing Bridge
session/keychain is recoverable. Matching Bridge state, key material and the
consumer's connection details must be recovered together during acceptance.

## Workflow decisions awaiting the operator

| Question | Required decision before activation |
| --- | --- |
| Is inbound-mail automation wanted? | Approve it as a separate optional workflow, or leave it disabled |
| Which dedicated root-domain service address/account? | Select the address and approved account owner; do not share unrelated mailbox views |
| Which authenticated senders and attachment formats? | Choose a narrow allowlist and trusted sender-verification policy; From-address matching alone is insufficient |
| Which queued, processed and manual-review folders? | Define what is moved only after successful import, and preserve failures/unmatched mail for review |
| Retain the NFS consume route? | Review its writers, ownership, mount failure/recovery and polling as a distinct ingress, or remove it in the selected workflow change |
| Which key matches any existing Paperless state? | Resolve privately before adopting the configured runtime key; no secret is requested in chat or this repository |

These are soft blockers for this entry; other roadmap work can continue. No
catch-all mail rule or destructive processed-message action is installed.

## Remaining implementation and acceptance

Follow the [service-mail architecture](service-mail-architecture.md#inbound-imap-contract).
Co-locate one Bridge process with Paperless under its separate service user.
Require measured loopback-only IMAP/SMTP listeners for IPv4 and IPv6 and no
host/guest/Traefik/Tailnet publication. This repair does not enforce or prove
the actual listener addresses. Before accepting the pinned headless setup,
verify its account-specific split-mode configuration and unattended restart
behavior using the approved account; do not guess a CLI setting or parse a
real encrypted vault as part of source validation.

Proton documents combined mode as the default and split mode as separate
address views. Select split mode and give Paperless only the chosen service
address's connection details; a Bridge-state compromise still reaches the
underlying account boundary. See [Proton's mode guide](https://proton.me/support/difference-combined-addresses-mode-split-addresses-mode).
Use direct Proton SMTP submission for any outbound service mail; Bridge
remains the scoped inbound path.

After the workflow is selected, prepare reproducible/exportable Paperless
account/rule configuration and secure runtime IMAP credential delivery. Keep
unmatched/failed messages for manual review, distinguish successful processed
state, and bound polling/backlog, attachment size, worker/resource use and
storage consumption. Alert on sustained ingestion failure. The NFS path is
not approved by mail rules and currently lacks an accepted export/writer and
polling contract; do not rely on the commented polling setting as readiness.

On an authorized disposable target, prove allowed mail/attachments, unknown or
spoofed sender denial/review, unsupported formats, empty attachments,
duplicates, parser failure, interrupted/replayed ingestion, connection loss,
Bridge relogin, credential/key rotation and restoration. Verify no unrelated
address is visible, no socket is exposed, and no source message is lost when
import fails. Separate actual provider mail effects and state recovery from
source test results. R-05/R-06 and optional Matrix backup are not dependencies.

## Public validation

`checks.x86_64-linux.paperless-preparation` evaluates the real native module
with the wrapper: shared environment file for key gate/app services, exporter
ordering, unchanged upstream web launcher, preserved OCR/task-queue network
boundaries, disabled output and the native default when no custom key is
configured. It runs the synthetic renderer and Bridge-init cases in the Nix
build sandbox. A passing source check is not Paperless/Bridge compatibility,
successful ingestion or recovery acceptance.
