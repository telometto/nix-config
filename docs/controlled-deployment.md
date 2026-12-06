# R-12 controlled deployment preparation

This preparation builds on the merged [R-09 provenance contract (#7433)](https://github.com/telometto/nix-config/pull/7433).
The pinned deployer, declaration, CI checks and prepared-record tool are ready
for source review. **No target was contacted, copied to, activated or rebooted.**
Blizzard's monthly auto-upgrade is unchanged. R-12 remains In progress; this
path is not accepted for controlled cutover.

## Pin, declaration and authority

deploy-rs is pinned to `34e1c5895f8bfd00e2dfb12548c0041407dce717`, package version
1.0.0. Its public lock graph was resolved separately; every existing root input
pin and follow edge was preserved. It follows the repository's primary nixpkgs.

`deploy.nodes.blizzard` references the existing `nixosConfigurations.blizzard`,
public Tailnet IPv4 constant and existing owner-role username reference. It
creates no duplicate host, account, key, sudo rule or Nix trust policy. SSH uses
the ordinary user; the system profile activates as root through interactive
passworded sudo. Strict host-key checking and no agent forwarding are explicit.
The controller builds the configuration; existing Nix distributed-build
configuration is independent of deployment control.

The pinned [CLI implementation](https://github.com/serokell/deploy-rs/blob/34e1c5895f8bfd00e2dfb12548c0041407dce717/src/cli.rs)
adds password-input/prompt flags to its **default** sudo command for
`interactiveSudo=true`. A custom command bypasses that adjustment, so the
declaration preserves the default. During a future authorized rehearsal, enter
the password directly in the operator terminal; never put it in arguments,
files, CI variables, receipts or chat. Target sudo-rs/PAM behavior has not been
tested by this change, and no credentials were accessed.

Automatic activation rollback and connection-confirmation rollback are enabled,
with 600-second activation and 60-second confirmation limits. Default NixOS
activation switches the running system. These are proposed disposable-test
limits, not measured Blizzard limits. SSH confirmation does not prove application
health, data compatibility, reboot or console recovery. Future acceptance must
record effective settings because CLI overrides can weaken the declaration.

`packages.x86_64-linux.deploy-rs` and `apps.x86_64-linux.deploy` expose the pin.
Building/evaluating them does not deploy. Do not invoke the deploy app against
Blizzard before the gates below and separate deployment authorization. Snowfall
ownership is a workflow policy; the output alone cannot prevent another machine
with equivalent authority from attempting deployment. R-07 supplies the access
contract; accepted LAN/manual and console recovery must remain available.

Clean flakes supply `system.configurationRevision=self.rev`; dirty checkouts
do not invent a clean revision. Record actual current and booted closures
separately. Deployment control files use `/run/deploy-rs`, owned by root with
mode 0700. The pinned waiter trusts predictable marker filenames; keeping them
out of shared `/tmp` prevents unprivileged target processes from forging
readiness or cancellation. Blizzard's [tmpfiles policy](../hosts/blizzard/security/deployment.nix)
recreates the private directory at boot. Both activation and its waiter use the
existing root sudo authority; ordinary-user SSH is unchanged.

The directory must already exist before starting the deployer: the waiter may
start before the new configuration activates. Before the first separately
authorized rehearsal on an older target, provision it through the existing
trusted administration path:

```bash
sudo install -d -o root -g root -m 0700 /run/deploy-rs
sudo stat -c '%U %G %a %F' /run/deploy-rs
```

Require a real directory reporting `root root 700 directory`. Until the tmpfiles
policy is installed, repeat this after a reboot; `/run` is volatile. Include this
ownership/mode check in every rehearsal's preflight, and retain the private
`tempPath` when reviewing effective CLI settings.

The root system profile remains under `/nix/var/nix/profiles/system`.
Logging defaults to stderr; if retaining
reviewed logs, explicitly choose a restricted XDG state/evidence directory,
not a new visible home directory or the public source tree.

## Prepared records without target access

The `deployment-record` package now also supplies `deployment-prepare`. It reads
only public Git identity/status and `flake.lock` bytes. It requires the repository
root and clean committed source, including no untracked files. The caller supplies
the already-built intended toplevel, pinned deployer closure/version and redacted
controller identifier. Supplied metadata is schema-checked, not independently
measured. The tool rejects a changed lock/source and output inside the checkout.
It atomically publishes a new mode 0600 file without overwriting an existing
file or symlink.

After the operator builds the exact reviewed source and tool:

```bash
deployment-prepare \
  --repo "$reviewed_checkout" \
  --toplevel "$intended_toplevel" \
  --deployer-closure "$pinned_deployer_closure" \
  --tool-version "$pinned_deployer_version" \
  --controller "$redacted_operator_id" \
  --output "$restricted_evidence_directory/prepared.json"
deployment-record "$restricted_evidence_directory/prepared.json"
```

These commands do not build, run a deployer, query hosts, inspect private inputs
or read credentials. The output remains `result=prepared`; target, rollback
and independent-copy observations remain unknown, with empty health/evidence,
container and guest lists. A valid file/build is not successful deployment
evidence. Preparation checks one point in time, not a transactional checkout
lock; verify the same immutable source again before an eventual attempt.

Keep prepared and failed attempts. Following an authorized attempt, create a
separate final [R-09 record](deployment-provenance.md) with actual observations,
exact-revision CI/build/evaluation, health thresholds and retained rollback and
recovery evidence. Remote observation and final receipt capture are not yet
automated by this preparation.

## Validation boundary

CI now discovers every deployment node/profile and evaluates its activation
derivation. The pinned `deploy-schema` and `deploy-activate` checks are added
alongside existing checks. They validate schema and activation entry points;
they do not execute activation. Building Blizzard's activation package can build
its full system closure and requires private-input-capable CI.

The public `controlled-deployment` check packages the real pinned activator
around an inert payload. It checks the actual deploy schema/entry points,
normal-user/interactive-sudo policy, timeouts, host-key/agent settings, exact
configuration reference, clean/dirty revision behavior and the root-only
runtime-directory rule. A waiter-only fixture plants forged readiness and
cancellation markers in synthetic shared temporary storage and verifies that
the private waiter ignores them while accepting markers in its own directory.
It runs no activation and does not impersonate a target user. Five synthetic
Git/record cases cover clean identity, dirty/untracked rejection, private atomic
publication, no overwrite, CLI boundaries and packaged CLI operation. The real
CI evaluator has synthetic success/failure fixtures. The deployer package's
27 upstream unit tests also pass. None proves target sudo, health or rollback.

No local root-flake evaluation or private input access was performed. Current
CI is the source of truth for full host evaluation. The synthetic activation
payload is built and inspected only; no disposable SSH deployment or actual
activation was run.

## Decisions and acceptance before cutover

| Gate | Evidence still needed |
| --- | --- |
| Controller and identities | Snowfall checkout/evidence owner, ordinary-user access, known host key and R-07 peers; preserve LAN/manual and console recovery |
| Disposable deployment | Two visibly different generations; terminal password and denied/wrong-password handling, successful activation and exact final receipts |
| Health/failure policy | Select host/storage/guest/Matrix/workload probes, vantages, thresholds and deadlines. Fail health and interrupt connectivity; prove rollback and accurate failed/rolled-back receipts |
| Retention | Retain a known-good closure with a durable GC root **and** usable profile generation/boot entry. Exercise weekly seven-day GC and manual `nGc -d`; a closure alone preserves no boot menu entry |
| Reboot/recovery | Reboot disposable target and recover via console with management unavailable; separately prove Blizzard console/boot selection, Secure Boot/ZFS and data-format recovery |
| Source and approval | Exact clean revision's private-capable CI/build evidence, reviewed effective tool/settings, restricted evidence retention and independent copy |
| Update authority | Disable Blizzard auto-upgrade in a separate explicit host override only after accepted controlled cutover; its existing authority remains active until then |

Questions for `codex/r12-controlled-deployment-preparation`: controller/evidence
owner, health/failure/retention thresholds, disposable target and console path,
and a separately authorized rehearsal/cutover window. R-07 access choices also
remain open. These soft gates do not block source review and do not authorize
deployment now.
