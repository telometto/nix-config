## CI/CD Reference

GitHub Actions automation for the nix-config repository. The pipelines handle
formatting, validation, compliance, security, and automatic flake lock updates.

______________________________________________________________________

### Introduction

Workflows that evaluate the flake or `nixosConfigurations` require access to
the private `nix-secrets` SSH flake input. Without the deploy key,
`nix flake check` fails because Nix cannot fetch the private repository.

Note: not every workflow that runs a `nix` command needs this key. `auto-format.yml`
runs `nix fmt` (formatting only, no evaluation), and `update-dashboards.yml` uses
`nix-hash` only — neither requires the SSH deploy key.

**SSH_DEPLOY_KEY requirement:** Workflows that evaluate the flake —
`flake-check` (including workers reused by `affected-checks`), `validate-config`, `update-nix-lock`, `health-check`, and
`update-nix-lock-recreate` — use `webfactory/ssh-agent@v0.10.0` with
`secrets.SSH_DEPLOY_KEY`. To set this up:

1. Generate a dedicated SSH key pair: `ssh-keygen -t ed25519 -C "github-actions"`
1. Add the **public key** as a deploy key on the `nix-secrets` repository
   (Settings → Deploy keys, read-only is sufficient).
1. Add the **private key** as a repository secret named `SSH_DEPLOY_KEY` on
   this repository (Settings → Secrets and variables → Actions).

Without this secret, any workflow that evaluates the flake will fail with an
SSH authentication error.

**PAT_TOKEN requirement:** `update-nix-lock.yml` and `update-nix-lock-recreate.yml`
use a personal access token when creating or updating lock-file pull requests.
A PR opened with the
built-in `GITHUB_TOKEN` does not trigger the validation workflows that gate
auto-merge.

For a fine-grained token, grant this repository read/write access to
**Contents** and **Pull requests**. For a classic token, grant the `repo` scope.
Store it as the repository Actions secret `PAT_TOKEN`, and rotate the secret
before the token expires. The workflow validates the token before installing
Nix and reports whether it is missing, invalid, or lacks push access.

`auto-format.yml` also uses `PAT_TOKEN` for checkout and formatting pushes so
validation runs automatically on the corrected commit. Formatting commits do
not include a CI skip marker. The formatter runs when supported source files
(including Python), `ruff.toml`, or `flake.lock` change, since lock updates can
change formatter versions even when no source files change. Formatter failures
fail the job before any commit or push. A follow-up run stops without committing
when the files are already formatted. `ruff.toml` keeps the Python lint rule
selection explicit across formatter upgrades.

______________________________________________________________________

### Auto-Merge Chain

The primary lock-file automation (`update-nix-lock.yml`) opens a PR, then
blocks on the full validation suite before enabling auto-merge. A separate
monthly workflow recreates the lock file from scratch.

```mermaid
flowchart TD
    A[update-nix-lock.yml\ncron every 3h] -->|opens PR| S[affected-checks.yml]
    S -->|requests full validation| B[flake-check.yml]
    A -->|opens PR| C[validate-config.yml\ndiscover-hosts]
    C --> D["validate (snowfall)"]
    C --> E["validate (blizzard)"]
    C --> F["validate (avalanche)"]
    C --> G["validate (kaizer)"]
    B --> H{All checks pass?}
    D --> H
    E --> H
    F --> H
    G --> H
    H -->|yes| I[auto-merge PR]
    H -->|no| J[PR stays open]

    K[update-nix-lock-recreate.yml\ncron 1st of month] -->|opens separate PR| L[manual review\nor auto-merge]
```

______________________________________________________________________

### Full Workflow Reference

| Workflow | Trigger | Purpose | Auto-commits? |
|----------|---------|---------|--------------|
| `auto-format.yml` | PR / push to main / manual | Runs `nix fmt`, commits formatted changes back to the branch, comments on PR, enables auto-merge | Yes — formats in-place |
| `affected-checks.yml` | PR opened / synchronize / reopened | Builds selected checks for mapped changes using reusable workers; requests full validation for shared changes or PRs with auto-merge enabled | No |
| `flake-check.yml` | PR ready for review / auto-merge enabled / push to main / manual / nightly 02:17 UTC | Full validation evaluates every output, builds every declared check, and reports required `flake-check` and `full-suite` gates; also provides reusable affected workers with different gate names | No |
| `validate-config.yml` | PR / push to main / manual | Reads the public physical-host inventory, evaluates each host's `config.system.build.toplevel` with `nix eval` in a matrix, and evaluates the Home Manager users attrset | No |
| `change-impact-analysis.yml` | PR | Diffs changed files under `hosts/`, `modules/`, `home/`, `vms/`, `lib/`, `flake.*`, posts impact report as a PR comment | No |
| `compliance-check.yml` | PR / push / cron Mon 09:00 | Runs `deadnix` and other Nix linters, comments results | No |
| `doc-drift.yml` | PR | Warns if code changes ship without any `docs/*.md` or `*.md` updates | No |
| `flake-freshness.yml` | cron Mon 08:00 / manual | Walks `flake.lock`, flags inputs older than 90 days via a GitHub Issue | No (opens Issue) |
| `health-check.yml` | cron daily 06:00 / manual | Discovers hosts, builds `config.system.build.toplevel` for each, opens or updates a bot-created infrastructure Issue on failure, and closes matching Issues after an authoritative recovery | No (opens, comments on, and closes Issues) |
| `security-audit.yml` | cron Mon 02:00 / manual | Runs `gitleaks`; greps for `openFirewall.*true` | No |
| `update-nix-lock.yml` | cron every 3h / manual | Runs `update-flake-lock`, opens PR, waits for `flake-check`, `full-suite`, and the full validate matrix, then enables auto-merge for the validated revision | Yes — lock file |
| `update-nix-lock-recreate.yml` | cron 1st of month 03:00 / manual | `nix flake update --recreate-lock-file`, opens PR via `peter-evans/create-pull-request@v7`, auto-merge | Yes — lock file |
| `update-dashboards.yml` | cron Mon 09:00 / manual | Polls Grafana.com API for new revisions of dashboards 1860 and 315, opens PR if newer revision found | No (opens PR) |
| `copilot-auto-merge.yml` | PR review submitted | Arms auto-merge when `copilot-pull-request-reviewer[bot]` submits a review with zero inline comments; disabled when inline comments exist. Merge still gated by branch protection. | No |

______________________________________________________________________

### Conditional Flake Check

The Affected Checks workflow handles ordinary PR opens, pushes, and reopens;
there are no workflow-level path filters. The classifier uses the PR merge-base to head
diff, or the complete push before-to-after range. Rename detection is disabled
so both old and new paths contribute requirements, including deleted inputs.
Mixed changes select the union. Missing commits, invalid endpoints, or unavailable
history request the full suite. Affected selections reuse the workers in
`flake-check.yml`; full selections request a separate direct Flake Check run
instead of duplicating its builds. This includes shared/unknown changes and
subsequent pushes to a PR with auto-merge enabled.

Direct Flake Check runs always force full coverage. They run when a PR is marked
ready for review or auto-merge is enabled, on pushes to main, on manual dispatch,
and nightly at 02:17 UTC. Ordinary affected suites never publish required
`flake-check` or `full-suite` results. Those checks remain pending for a mapped
PR until full validation is requested.

The dependency map lives in `.github/scripts/flake_ci.py`. It deliberately uses
exact filenames for configuration modules: new auto-loaded files default to
full coverage until their dependencies are reviewed. The executable contracts
under `.github/tests/` run before classification on every invocation.

| Changed inputs | Selected work |
|----------------|---------------|
| Markdown documentation | Formatting; no global output evaluation |
| Cloudflare collector, fixtures, dashboard, service module, or alerts | Cloudflare metrics and formatting |
| CrowdSec packages, Python fixtures, dashboard, monitoring, or contract definitions | CrowdSec HTTP/observability, three runtime fixtures, and formatting where applicable |
| CrowdSec service/security configuration | CrowdSec checks and fixtures, Matrix, publication, blackbox, network-policy, and formatting |
| Security-log archive module, package, host wiring, alerts, or fixtures | Archive sanitization/durability/protocol and alert checks, the two-VM archive runtime check, and formatting; CrowdSec producers also select archive checks |
| Host-access audit module, package or fixtures | Host metadata/privacy, real search/recovery, disposable kernel capture and archive checks as mapped; shared audit status code also selects host checks |
| Matrix service modules and VM/storage files | `identity-oidc`, Matrix baseline/WhatsApp, publication, blackbox, network-policy, and formatting |
| Jellyfin service/GPU/web modules and VM/settings files | Jellyfin firewall and MicroVM contracts, and formatting |
| Blackbox module, target configuration, or availability dashboard | Blackbox observability and formatting |
| Snowfall package list or `zeno-snowfall` user override | Checks consuming Snowfall's configuration and HM composition, plus formatting; physical-host evaluation remains in Configuration Validation |
| Other existing check definitions | Their check and formatting |
| Lockfile, flake, treefmt, CI control scripts/tests/workflow, shared helpers/loaders/core/VM infrastructure, or any unmapped runtime file | Full suite |

The deployment-record schema also defines runtime image option types through
`lib/oci-image-reference.nix`; schema-only changes therefore select the full
suite and trigger the separate Configuration Validation workflow.

Mapped changes build their selected checks, which evaluate their own dependencies;
they do not first evaluate unrelated flake outputs. Full runs retain global output
evaluation. The separate Configuration Validation workflow continues to evaluate
all physical hosts for Nix changes. Unknown runtime inputs remain conservative
full runs until their dependencies are reviewed.
Formatting selection follows the current treefmt extensions and excludes
workflow YAML and lockfiles; a full run always builds formatting.

The `grouped` job first runs `evaluate-flake-outputs.sh` when selected. It keeps
each output evaluation in a separate Nix process to bound memory. It then builds
short checks sequentially on that runner for cache reuse. The
`microvm-lifecycle` check runs concurrently on its own runner whenever selected.
Its QEMU configuration and lifecycle coverage are unchanged.

Full runs discover the current `checks.x86_64-linux` attribute names from Nix
and build every declaration, including future checks, formatting, and
`jellyfin-microvm`. Lifecycle is excluded from the grouped loop because its
separate job builds it. The Jellyfin MicroVM check evaluates assertions and
builds a marker; it does not boot a guest.

For CrowdSec selections, all grouped Nix builds and fixture preparation finish
with private-input SSH available. The workflow then stops the agent, clears its
credential environment, and runs all three Python runtime fixtures explicitly
without `SSH_AUTH_SOCK` or `SSH_AGENT_PID`. No later Nix work requires an agent
restart. Evaluation and Nix build failures pass diagnostics through
`redact-secrets.sh`; fixture preparation failures also propagate to the gate.

The full workflow's final job is named exactly `flake-check` and uses `always()`. It requires
classifier success, a valid selection plan, and success for each selected
worker. Only unselected workers may be skipped; selected skips, failures,
cancellations, missing results, and inconsistent plans fail the gate. The
lock-update workflow continues to require this check on the exact PR head SHA.
The reusable affected invocation reports `affected-checks` instead.

The full workflow's second coverage gate is named `full-suite`. Both required
gates explicitly reject partial plans, even if all selected checks succeeded.
The reusable affected invocation reports `affected-checks-only` instead, even
if conservative fallback selects a full plan. Both jobs use `always()`; an
affected run never reports a skipped `full-suite` job, because GitHub accepts
skipped required jobs as passing. Selected failures, cancellations, or missing
results prevent either gate from succeeding.

Affected runs belong to the Affected Checks workflow's check suite, including
their reusable jobs. Later affected suites therefore cannot supersede the full
workflow's required results for an unchanged revision. A ready-for-review full
result remains eligible after the PR is closed and reopened without changing
its head; a changed head needs fresh full validation.

### Full Validation Before Merging

For this personally owned repository, use a required status check rather than a
GitHub merge queue, which requires organization ownership. Require `format`,
`flake-check`, and `full-suite` from GitHub Actions, and require the PR branch to
be up to date with `main`. Updating a branch changes its revision and requires
fresh full validation; a success on an older revision cannot authorize merging.

To request full validation for an ordinary PR, mark it ready for review, enable
auto-merge, or run **Flake Check → Run workflow** on its branch. From the CLI:

```bash
gh workflow run flake-check.yml --ref <pr-branch>
```

Auto Format and Copilot merge automation explicitly dispatch this workflow before
arming auto-merge, since the built-in token does not trigger the
`auto_merge_enabled` event. The helper reads the current same-repository PR head,
passes its SHA to the dispatch, and matches that head when enabling auto-merge.
If the branch moves before the dispatched run starts, classification fails
instead of validating a different revision. A well-formed moved request emits
only a recovery flag, with no selection plan. The `repair-stale` job then requests
a fresh full suite for the revision to which that dispatch resolved, preserving
the SHA guard on the replacement. If the branch moves again, the next rejected
request repeats this recovery. A new suite is necessary because the rejected
dispatch created a newer failed suite on the resolved commit; keeping an older
successful run alone would not restore the required result.

The affected caller declares the reusable workflow's `actions: write` permission
ceiling because GitHub validates permissions even for skipped callee jobs. The
callee restricts its classifier and build jobs to `contents: read`; the write
permission is used only by the guarded repair job, which cannot run for affected
invocations.

The helper considers only the latest
Flake Check workflow run for that head. Completed reuse requires a successful
run conclusion and successful `flake-check` and `full-suite` gates. Active reuse
requires verified full coverage and no terminal failure of either selected
worker (`grouped` and `lifecycle`) or either required gate. Pending workers and
gates remain reusable. A newer
failed, partial, or unverifiable run requires a new dispatch; an older success
cannot suppress the retry.

Affected runs and direct full requests use separate workflow suites and branch
concurrency groups. Full-request groups additionally include the requested SHA,
or the PR head SHA for native PR events. A stale request for A that resolves to B
therefore cannot cancel B's valid run before its SHA guard executes. Requests
replace earlier full runs only for the same source branch and requested revision.
Affected workers retain branch-wide cancellation. Affected runs and full runs
for different revisions can overlap. Heavy checks remain
serialized within each grouped runner, and full output evaluations remain
isolated to bound disk and memory use on free-tier runners.

Lock updates affect every input consumer and already select full coverage. The
incremental update workflow waits for the full gate before enabling auto-merge;
monthly PR creation uses `PAT_TOKEN` so its validation workflows run automatically.

The status-check settings are prepared in
[`.github/required-checks.json`](../.github/required-checks.json). They preserve
the existing `format` and `flake-check` requirements, add `full-suite`, and set
strict branch freshness. This file does not configure GitHub by itself.

Roll out the gate without an interval where partial coverage can merge:

1. Publish the CI change as a PR and wait for its `full-suite` check to pass.
   CI-control changes select full coverage, including on this bootstrap PR.

1. Re-read the current required checks and preserve any requirements added since
   the settings file was prepared. Apply only the required-status-check update:

   ```bash
   gh api --method PATCH \
     repos/telometto/nix-config/branches/main/protection/required_status_checks \
     --input .github/required-checks.json
   ```

1. Merge the CI PR through the required checks. Other PR branches must include
   the updated `main` before they can merge. Keep existing administrator,
   review, conversation, force-push, and deletion rules unchanged.

Rollout acceptance must also verify that a dispatched full run satisfies
`full-suite` on a PR under these classic branch-protection settings. GitHub
[documents that workflow-dispatch job checks do not satisfy branch rulesets](https://docs.github.com/en/pull-requests/how-tos/merge-and-close-pull-requests/troubleshooting-required-status-checks#checks-from-some-workflow-jobs-are-not-evaluated).
Equivalent behavior for classic required-status-check protection has not been
established here; local fixtures do not prove live merge-gate acceptance.

The separate host and Home Manager validation workflow remains in place.
Daily health-check host builds supplement the nightly explicit check builds.
Conditional Flake Check independently builds the formatting check against the
tracked PR snapshot when relevant changes select it, even when Auto Format
succeeds.

For local classifier and gate validation without Nix or the private input:

```bash
python3 -B -m unittest discover -s .github/tests -v
git diff --check
```

These tests cover real multi-commit Git histories, divergent PR bases, renames,
deletions, missing history, conservative selection, future check discovery, and
final-gate success/failure behavior. They also cover mixed workflow-run histories,
model both event admission orders using the workflow's concurrency expressions,
execute stale-dispatch recovery and check latest-suite eligibility, reject failed
workers while other work is pending,
and execute Auto Format's shell step to verify formatter failure propagation
and success without changes. They do not
validate Linux Nix evaluation, builds, credentials, or runner behavior; use
current CI for that evidence.
Parallelism may reduce wall time but can increase runner minutes. No timing
improvement has been measured for this workflow.

The reusable MicroVM library is a required, locked public flake input; normal
CI and checkouts do not need a sibling repository. Its package, upstream
MicroVM and formatter inputs follow the deployment inputs.
`checks.x86_64-linux.microvm-library` covers the real public infrastructure,
constructor assembly and compatible guest profile contracts. It also enforces
positive guest assertions, observable helper selection and caller-selected
constructor dependencies. Shared VM/flake changes select the full suite,
which discovers this check automatically.

The public-only [`microvm-library-dev.nix`](../tests/microvm-library-dev.nix)
entry point selects only public nodes from the deployment lockfile. It can
also accept an explicit library flake reference (`git+file://` for a checkout);
see the [library workflow](../vms/README.md#reusable-library-integration). It never
imports the root flake or private payloads. Public fixtures supplement full
private host/guest evaluation in CI; neither their evaluation nor the separate
Actual smoke test establishes runtime acceptance for every workload.

______________________________________________________________________

### Scheduled Workflows

These scheduled runs supplement event and manual triggers:

**Daily**

- **`flake-check.yml`** (02:17 UTC) — Full output evaluation and every declared
  check, with lifecycle on a separate runner and all three CrowdSec fixtures.

- **`health-check.yml`** (06:00) — Full host build to catch regressions that
  slipped through PR checks. On failure, opens an `infrastructure` / `urgent`
  GitHub Issue or comments on every matching open bot-created Issue. A successful
  run closes those Issues only when it tested the current default-branch head,
  after adding a recovery comment with the workflow-run link.

**Weekly (Monday)**

- **`flake-freshness.yml`** (08:00) — Opens a GitHub Issue listing any flake
  inputs that have not been updated in more than 90 days.
- **`compliance-check.yml`** (09:00) — Re-runs linters on the current main
  branch, not just on PRs.
- **`update-dashboards.yml`** (09:00) — Checks for upstream Grafana dashboard
  updates and opens a PR when a new revision is available.
- **`security-audit.yml`** (02:00) — Secret scanning and firewall hygiene check.

**Every 3 hours**

- **`update-nix-lock.yml`** — The primary lock-file automation. Uses
  DeterminateSystems/update-flake-lock@v28. Opens a PR only when inputs have
  actually changed, then blocks on the full validation suite before merging.

**Monthly (1st of month)**

- **`update-nix-lock-recreate.yml`** (03:00) — Regenerates the lock file from
  scratch (not just an incremental update), as a safety net for any inputs that
  the incremental updater might have pinned to a stale state.

______________________________________________________________________

### PR Workflows

These workflows handle PR feedback and requested merge validation:

| Workflow | What it checks |
|----------|---------------|
| `auto-format.yml` | Formats all files and commits back; if this commits, the PR diff is automatically clean |
| `affected-checks.yml` | Classifies the complete PR diff, reuses workers for selected checks, and requests a separate full run for shared changes or PRs with auto-merge enabled |
| `flake-check.yml` | Requested full validation evaluates all outputs, builds every declared check, runs CrowdSec fixtures without SSH credentials, and reports required `flake-check` and `full-suite` gates |
| `validate-config.yml` | Evaluates each host's `config.system.build.toplevel` with `nix eval` in a matrix (does not perform a full build) |
| `change-impact-analysis.yml` | Posts a comment summarising which layer (hosts, modules, home, vms, lib, flake) is affected |
| `compliance-check.yml` | Dead-code linting and other Nix hygiene checks |
| `doc-drift.yml` | Warns when code changes land without documentation updates |

The `update-nix-lock.yml` workflow explicitly waits for `flake-check`, `full-suite`,
`discover-hosts`, and every `validate (<hostname>)` matrix job before it
enables auto-merge on lock-file PRs. Adding a new host to `lib/physical-hosts.json` therefore
automatically extends the gate — no workflow file changes needed.

______________________________________________________________________

### Adding a New Host

Add a unique lowercase hostname to
[`lib/physical-hosts.json`](../lib/physical-hosts.json). The flake constructs
physical outputs from this inventory; Configuration Validation, Health Check,
compliance and impact reports use
[`discover_hosts.py`](../.github/scripts/discover_hosts.py) rather than parsing
Nix source. The discovery jobs check out only the helper and public JSON file;
they need neither Nix nor private-input credentials. Invalid, empty or duplicate
inventories fail before emitting a matrix. Existing validation/health jobs and
lock-update gates expand automatically, without workflow edits.

The `architecture-inventory` flake check covers physical/guest output assembly,
registry/output consistency and the embedded FlareSolverr exception. It runs
the actual discovery, completeness and impact-report shell blocks against
synthetic local repositories, including empty inventories and inventory-only
changes. The Nix contracts also support pure public evaluation:

```bash
python3 -B -m unittest discover -s .github/tests -v
nix-instantiate --eval --strict --json tests/architecture-inventory.nix
```

The existing `role-defaults` check additionally evaluates the real NixOS role
assertion for neither, desktop-only, server-only and conflicting selections.
Private host evaluation remains a separate CI responsibility.

### Controlled deployment evaluation

The evaluator explicitly discovers `deploy.nodes` and each profile and evaluates
its activation derivation. Root checks include pinned deploy-rs `deploy-schema`
and `deploy-activate`, plus the public `controlled-deployment` contract. These
checks package and inspect activation entry points; CI does not execute them.
The real Blizzard activation package may build its full system closure. See
[R-12 preparation and remaining acceptance](controlled-deployment.md).
