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
`flake-check`, `validate-config`, `update-nix-lock`, `health-check`, and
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
When automation uses `GITHUB_TOKEN`, GitHub
[requires approval for PR runs](https://docs.github.com/en/actions/how-tos/write-workflows/choose-when-workflows-run/trigger-a-workflow#triggering-a-workflow-from-a-workflow)
triggered by `opened`, `synchronize`, or `reopened`. The PAT lets these checks
start unattended.

For a fine-grained token, grant this repository read/write access to
**Contents** and **Pull requests**. For a classic token, grant the `repo` scope.
Store it as the repository Actions secret `PAT_TOKEN`, and rotate the secret
before the token expires. Only the incremental workflow checks for a missing
or invalid token and verifies push access before installing Nix. Monthly
recreation uses the token when creating the PR and relies on branch protection
after enabling auto-merge.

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
    A[update-nix-lock.yml\ncron every 3h] -->|opens PR| B[flake-check.yml]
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
    H -->|yes| M{Validation still current and no blocking Copilot review?}
    M -->|yes| I[enable auto-merge]
    M -->|no| J
    H -->|no| J[PR stays open]

    K[update-nix-lock-recreate.yml\ncron 1st of month] -->|opens separate PR| L[manual review\nor auto-merge]
```

______________________________________________________________________

### Full Workflow Reference

| Workflow | Trigger | Purpose | Auto-commits? |
|----------|---------|---------|--------------|
| `auto-format.yml` | PR / push to main or testing / manual | Runs `nix fmt`, commits formatted changes back to the branch, comments on PR, enables auto-merge except on incremental lock PRs | Yes — formats in-place |
| `flake-check.yml` | PR open, synchronize, reopen, ready for review or auto-merge enabled / push to main / manual / nightly 02:17 UTC | Selects affected checks or runs full validation. Only full PR validation publishes the merge gates. | No |
| `validate-config.yml` | Matching paths on PR open, synchronize, reopen or ready for review targeting main / push to main with matching paths / manual | Reads the public physical-host inventory, evaluates each host's `config.system.build.toplevel` with `nix eval` in a matrix, and evaluates the Home Manager users attrset | No |
| `change-impact-analysis.yml` | PR | Diffs changed files under `hosts/`, `modules/`, `home/`, `vms/`, `lib/`, `flake.*`, posts impact report as a PR comment | No |
| `compliance-check.yml` | PR / push / cron Mon 09:00 | Runs `deadnix` and other Nix linters, comments results | No |
| `doc-drift.yml` | PR | Warns if code changes ship without any `docs/*.md` or `*.md` updates | No |
| `flake-freshness.yml` | cron Mon 08:00 / manual | Walks `flake.lock`, flags inputs older than 90 days via a GitHub Issue | No (opens Issue) |
| `health-check.yml` | cron daily 06:00 / manual | Discovers hosts, builds `config.system.build.toplevel` for each, opens or updates a bot-created infrastructure Issue on failure, and closes matching Issues after an authoritative recovery | No (opens, comments on, and closes Issues) |
| `security-audit.yml` | cron Mon 02:00 / manual | Runs `gitleaks`; greps for `openFirewall.*true` | No |
| `update-nix-lock.yml` | cron every 3h / manual | Runs `update-flake-lock`, opens PR, waits for `flake-check`, `full-suite`, and the full validate matrix, then checks the latest Copilot review before enabling auto-merge | Yes — lock file |
| `update-nix-lock-recreate.yml` | cron 1st of month 03:00 / manual | `nix flake update --recreate-lock-file`, opens PR via `peter-evans/create-pull-request@v7`, auto-merge | Yes — lock file |
| `update-dashboards.yml` | cron Mon 09:00 / manual | Polls Grafana.com API for new revisions of dashboards 1860 and 315, opens PR if newer revision found | No (opens PR) |
| `copilot-auto-merge.yml` | PR review submitted | Arms auto-merge for a Copilot comment or approval with zero inline comments except on incremental lock PRs. Inline comments disable auto-merge. Merge still gated by branch protection. | No |

______________________________________________________________________

### Conditional Flake Check

Flake Check handles PR events directly without path filters. On open,
synchronize and reopen it compares the merge base with the PR head. Rename
detection is disabled so additions and deletions both contribute requirements.
Mixed changes select the union. Invalid endpoints, unavailable history,
shared inputs and unknown runtime changes select full validation.

Marking a PR ready for review, enabling auto-merge, pushing with auto-merge
enabled or pushing the formatter's `style: automatic formatting by treefmt`
commit also selects full validation. The commit subject can only increase
coverage. Full validation runs on pushes to main, manual dispatch and the
nightly schedule at 02:17 UTC. Fork PRs skip private workers and cannot
publish the merge gates.

The dependency map lives in `.github/scripts/flake_ci.py`. It deliberately uses
exact filenames for configuration modules: new auto-loaded files default to
full coverage until their dependencies are reviewed. The executable contracts
under `.github/tests/` run before classification on every invocation.

| Changed inputs | Selected work |
|----------------|---------------|
| Markdown documentation | Formatting; no global output evaluation |
| `modules/services/cloudflare-metrics.nix` | Full validation because the collector tests do not evaluate the NixOS service |
| Cloudflare collector, fixtures, dashboard, or alerts | Cloudflare metrics and formatting, plus `grafana-alerts` for alert definitions |
| CrowdSec packages, Python fixtures, dashboard, monitoring, or contract definitions | CrowdSec HTTP/observability, three runtime fixtures and formatting where applicable, plus `grafana-alerts` for alert definitions |
| CrowdSec service/security configuration | CrowdSec checks and fixtures, Matrix, publication, blackbox, network-policy, and formatting |
| Security-log archive module, package, alert specifications, or fixtures | Archive sanitization/durability/protocol and alert checks, the two-VM archive runtime check, and formatting. The service module and alert specifications also select `grafana-alerts`. CrowdSec producers also select archive checks |
| `hosts/blizzard/monitoring/security-log-archive.nix` | Full validation because this file also configures the collector. The runtime fixture supplies its own repository ID |
| Kaizer KWallet TPM, Blizzard and Snowfall host access audit, Blizzard service access audit or Snowfall security log archive host files | Full validation because the focused checks use fixtures in place of these host settings |
| Host-access audit module, package or fixtures | Host metadata/privacy, real search/recovery, disposable kernel capture and archive checks as mapped; shared audit status code also selects host checks |
| Matrix service modules and VM/storage files | `identity-oidc`, Matrix baseline/WhatsApp, publication, blackbox, network-policy, and formatting |
| Jellyfin service/GPU/web modules and `vms/jellyfin.nix` | Jellyfin firewall and MicroVM contracts, and formatting |
| `vms/jellyfin-settings.nix` | Full validation because the Jellyfin contracts substitute fixture settings |
| `modules/services/qbittorrent.nix` or `modules/services/sabnzbd.nix` | Downloader sandbox and runtime checks, `microvm-library` guest contracts and formatting, plus `cross-seed` for qBittorrent |
| Blackbox module, target configuration, or availability dashboard | Blackbox observability and formatting, plus `grafana-alerts` for the module and targets |
| Snowfall package list or mapped user override | Checks consuming Snowfall's configuration and HM composition, plus formatting; the separate host matrix depends on the PR base |
| Other existing check definitions | Their check and formatting |
| Lockfile, flake, treefmt, CI control scripts/tests/workflow, shared helpers/loaders/core/VM infrastructure, or any unmapped runtime file | Full suite |

The deployment-record schema also defines runtime image option types through
`lib/oci-image-reference.nix`; schema-only changes therefore select the full
suite and match the path filter for Configuration Validation.

Mapped changes build their selected checks, which evaluate their own dependencies;
they do not first evaluate unrelated flake outputs. Full runs retain global output
evaluation. Unknown runtime inputs select full runs until their dependencies
are reviewed.

Configuration Validation runs the physical-host matrix automatically for
matching paths on pushes to `main` and PRs targeting `main`. A mapped Snowfall
package change in a stacked PR targeting another branch can skip both global
output evaluation and the host matrix. To check all hosts before retargeting,
choose **Configuration Validation → Run workflow** and select the child branch.

Formatting selection follows the current treefmt extensions and excludes
workflow YAML and lockfiles; a full run always builds formatting.

Full runs start five independent jobs after classification. Each uses its own
`ubuntu-latest` runner and Nix store. Mapped changes start only the workers
needed for the selected checks.

| Worker | Responsibility |
|--------|----------------|
| `evaluate` | Run `evaluate-flake-outputs.sh` with a separate Nix process per output to bound memory |
| `deployment` | Build `deploy-activate`, `deploy-schema`, `controlled-deployment` and `deployment-provenance` |
| `runtime` | Build checks ending in `-runtime` and `beets-import` |
| `grouped` | Build all remaining checks and run the CrowdSec fixtures when selected |
| `lifecycle` | Build `microvm-lifecycle` with its existing QEMU configuration |

On full runs, `deployment`, `runtime` and `grouped` each discover the current
`checks.x86_64-linux` attribute names from Nix. They apply the same routing
rules so every declaration, including a new check absent from the dependency
map, goes to exactly one build worker. Each worker builds sequentially to
limit disk pressure and reuse dependencies. The `grouped` worker includes
formatting and `jellyfin-microvm`. The latter evaluates assertions and builds a
marker without booting a guest.

For CrowdSec selections, all grouped Nix builds and fixture preparation finish
with private-input SSH available. The workflow then stops the agent, clears its
credential environment, and runs all three Python runtime fixtures explicitly
without `SSH_AUTH_SOCK` or `SSH_AGENT_PID`. No later Nix work requires an agent
restart. Evaluation and Nix build failures pass diagnostics through
`redact-secrets.sh`; fixture preparation failures also propagate to the gate.

Both gates use `always()` and require a successful classifier and a valid plan.
Fresh builds must succeed for every selected worker and skip every unselected
worker. Missing results, unexpected skips, failures and cancellations fail
validation. Only full same-repository PR runs publish `flake-check` and
`full-suite`. Both reject partial plans. Other invocations use `affected-checks`
and `affected-checks-only` so a skipped job cannot satisfy a required check.

### Full Validation Before Merging

For this personally owned repository, use a required status check rather than a
GitHub merge queue, which requires organization ownership. Require `format`,
`flake-check`, and `full-suite` from GitHub Actions, and require the PR branch to
be up to date with `main`. Updating a branch changes its revision and requires
fresh full validation; a success on an older revision cannot authorize merging.

For a mapped change, choose **Re-run all jobs** or use
`gh run rerun <pr-run-id>` only on the latest native Flake Check
`pull_request` run matching the PR number, head SHA and current base SHA.
A [workflow rerun](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/re-run-workflows-and-jobs)
retains the original event and commit. Retargeting alone does not trigger
Flake Check. If no run matches, update the branch or trigger a fresh PR event
first, for example by marking the PR ready for review. A manual **Run workflow**
dispatch is diagnostic only. Its optional `expected_sha` rejects a moved branch.

Flake Check [queues](https://docs.github.com/en/actions/how-tos/write-workflows/choose-when-workflows-run/control-workflow-concurrency)
events by source repository, PR number and head SHA. Before starting workers,
the classifier filters other runs to the same PR, head and base. It ignores
queued first attempts and compares attempt start times because a retry keeps
its run ID. A pending retry, incomplete history or ambiguous ordering prevents
reuse. The latest attempt must have succeeded with both gates passing. The new
run records the source run ID, skips the workers and reports both gates on the
PR. Different heads can run independently.

On a matching PR run, **Re-run all jobs** runs the classifier again and
forces a fresh full build. On a full retry, both gates require a plan from
the current attempt and reject reuse of a previous run. Retrying only failed
jobs can retain an older success for a worker that failed in a newer run.
The gates reject retained full plans even when no intervening failure occurred.
Retrying workers on an affected-only plan still leaves both required checks
absent.

Auto Format and Copilot serialize requests for the same SHA. Only their
request jobs have Actions write access. They check out the request helper and
run selector from `main` and stop before arming auto-merge if either is missing.
The helper pins the open PR's source repository, original event base branch
and SHA, and expected head (the formatted commit or reviewed revision).
It rechecks them between polls, before requesting a rerun and before reporting
success. After inspecting jobs and logs, it reads the run history again. A
different run, attempt, status or conclusion restarts polling. It can reuse a
successful attempt with both gates or an active first attempt with a full plan
and no skipped or failed jobs. It waits for retries to
finish before evaluating their results. If an attempt finishes
with a partial plan or a failure, the helper requests a rerun of all jobs.
If classification stays pending, the helper times out without starting a
competing suite.

The request helper and incremental lock updater read all pages of workflow
runs and check the total count and unique run IDs. If GitHub returns incomplete
history, retry after runs settle or push a new revision. The classifier checks
the same evidence on its single page and starts fresh work if it is incomplete.

Auto Format, Copilot and both lock workflows share one auto-merge queue per
PR. Missing or malformed comment pages stop the decision. When a Copilot
review exists for the head, only a latest submitted review in `COMMENTED`
or `APPROVED` state with no inline comments permits enabling auto-merge.
All enable commands require the expected head SHA. Before enabling, Auto
Format and Copilot also verify that the live PR is open, ready, from this
repository and still matches the helper's head, base branch and base SHA.
Missing helper outputs prevent enabling. Copilot counts
inline comments with read access. Before changing auto-merge and again before
posting status, it checks the live PR head and confirms that the triggering
review is still Copilot's latest submission for that commit. If disabling
fails, the job requires explicit confirmation that auto-merge is off.
The PR or review can still change between the final API read and the write.

Lock updates select full coverage. The incremental workflow follows the PR
head and base for up to two hours and checks only native runs for that snapshot.
It requires both full gates in one successful Flake Check attempt and a
complete Configuration Validation matrix. For both workflows, the run title
records the PR number and base SHA from the triggering event. The updater
checks that title as well as the PR association, which can follow a newer
base. If the latest possible match lacks either piece of evidence, the
updater waits for confirmation or a newer complete attempt. Before accepting
success or failure, it checks both attempts and the PR again. A changed
head, base or attempt restarts polling.

If `main` advances or an older matrix lacks the event base in its title,
trigger a fresh PR event. Update the lock branch, reopen the PR or mark a
draft ready for review. With `flake.lock` in the diff, these events start both
workflows against the current base. Rerunning an old attempt retains its
original event. A manual matrix run cannot satisfy the updater.

If polling has timed out, first trigger the fresh PR checks above. Then
choose **Run workflow** for **Update Lockfile** on the current `main` branch
or wait for its next scheduled run. **Re-run all jobs** on the old updater
retains the original SHA, including the version of the run selector used
in the auto-merge queue.

Only the incremental updater can enable auto-merge on `update_flake_lock_action`.
It polls outside the queue so Copilot can still disable auto-merge. Once queued,
the updater rechecks both attempts, the latest submitted Copilot review for
that SHA and the live PR head and base. No submitted review is required.
The updater stops if the review was dismissed, has inline comments or
cannot be read. If validation changes in the queue or a later clean review clears a
block, start a new Update Lockfile run on `main` as described above.

Monthly PR creation uses `PAT_TOKEN` so validation starts automatically.
The monthly workflow requests auto-merge only when it creates or updates
the PR. An unchanged repeat leaves the current merge setting alone. Inside
the queue it checks the latest submitted Copilot review for the action's
head SHA and verifies that the PR is still open, ready and on the expected
branch and revision. A dismissal or inline comments block the request.
Branch protection enforces required checks on this PR.

The status-check settings are prepared in
[`.github/required-checks.json`](../.github/required-checks.json). They preserve
the existing `format` and `flake-check` requirements, add `full-suite`, and set
strict branch freshness. This file does not configure GitHub by itself.

Roll out the gate without an interval where partial coverage can merge:

1. Bring the bootstrap PR up to date with `main`. Record both SHAs and wait
   for `format`, `flake-check`, and `full-suite` to pass on that revision.

1. Check the PR merge box for that exact head. Confirm the native PR run
   satisfies the existing `flake-check` requirement and `full-suite` is visible.
   A successful Actions run alone cannot establish eligibility. If either
   check is missing or still expected, stop the rollout.

1. Immediately before enabling [strict checks](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-protected-branches/about-protected-branches#require-status-checks-before-merging),
   re-read `main` and the PR head. If either moved, update the branch and
   repeat validation. Compare the live check names, app IDs and strictness
   with the expected starting configuration immediately before the update.
   Stop on any difference and reconcile the proposed file with all existing
   requirements before proceeding. Verify the result with a fresh read.
   Run the block from the repository root in Bash.

   ```bash
   (
     set -euo pipefail
     endpoint='repos/{owner}/{repo}/branches/main/protection/required_status_checks'
     settings=.github/required-checks.json
     normalize='{strict, checks: (.checks | sort_by(.context, .app_id))}'
     target=$(jq -Sc "$normalize" "$settings")
     expected=$(jq -Sc '
       .strict = false |
       .checks -= [{"context":"full-suite","app_id":15368}]
     ' <<< "$target")
     current=$(gh api "$endpoint" | jq -Sc "$normalize")
     if [[ $current != "$expected" ]]; then
       echo "Required checks changed. Stop and reconcile the settings." >&2
       exit 1
     fi
     gh api --method PATCH "$endpoint" --input "$settings"
     actual=$(gh api "$endpoint" | jq -Sc "$normalize")
     if [[ $actual != "$target" ]]; then
       echo "Required checks differ from the proposed settings. Stop before merging." >&2
       exit 1
     fi
   )
   ```

1. Confirm the merge box now shows all three required checks passing on
   the current head. Merge the CI PR through the required checks. Other PRs must
   include the updated `main` before merging. Keep existing administrator,
   review, conversation, force-push, and deletion rules unchanged.

Auto Format and Copilot rely on the target branch's protection after requesting
validation. An unprotected target provides no such guarantee. GitHub
[documents that workflow-dispatch job checks do not satisfy branch rulesets](https://docs.github.com/en/pull-requests/how-tos/merge-and-close-pull-requests/troubleshooting-required-status-checks#checks-from-some-workflow-jobs-are-not-evaluated).
Equivalent behavior for classic required-status-check protection has not been
established here; local fixtures do not prove live merge-gate acceptance.

The separate host and Home Manager validation workflow remains in place.
Daily health-check host builds supplement the nightly explicit check builds.
Conditional Flake Check independently builds the formatting check against the
tracked PR snapshot when relevant changes select it, even when Auto Format
succeeds.

For local classifier and gate validation, use Python 3, Git, Bash, jq, and Node.js.
These fixtures need neither Nix nor the private input.

```bash
python3 -B -m unittest discover -s .github/tests -v
git diff --check
```

These tests cover real multi-commit Git histories, divergent PR bases, renames,
deletions, missing history, conservative selection, future check discovery, and
final-gate success/failure behavior. They also cover mixed workflow-run histories,
exercise queued PR events, explicit retries and pending classification, reject failed
workers while other work is pending, and discard stale lock update results.
Auto Format fixtures cover formatter and push failures, unchanged files, and
the pushed revision passed to full validation and auto-merge. Use current CI
for Linux Nix evaluation, builds, credentials, and runner behavior.

To measure hosted performance, compare equivalent full runs before and after
the split with cold and warm caches. Record elapsed time to both gates,
individual worker durations, total runner minutes, cache throttling and
available disk space. Check that each declared check built exactly once and
that a mapped change skipped every unneeded worker.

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
  check across five workers, including all three CrowdSec fixtures.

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
| `flake-check.yml` | Mapped changes receive affected checks. Full validation evaluates host toplevels, deployment profile paths, the formatter, checks and development shells. It builds every declared check, runs CrowdSec fixtures without SSH credentials, and reports required `flake-check` and `full-suite` gates |
| `validate-config.yml` | Evaluates each host's `config.system.build.toplevel` with `nix eval` in a matrix (does not perform a full build) |
| `change-impact-analysis.yml` | Posts a comment summarising which layer (hosts, modules, home, vms, lib, flake) is affected |
| `compliance-check.yml` | Dead-code linting and other Nix hygiene checks |
| `doc-drift.yml` | Warns when code changes land without documentation updates |

Before enabling auto-merge, `update-nix-lock.yml` requires both full gates
and a successful Configuration Validation run for the same PR number, head
SHA and event base SHA. Its latest attempt must include exactly one successful
`discover-hosts` job and one successful `validate (<hostname>)` job per entry
in `lib/physical-hosts.json` at that commit. Missing, duplicate, extra or
pending hosts block approval.
Results from separate attempts cannot complete the matrix.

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
