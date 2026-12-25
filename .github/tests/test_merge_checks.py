"""Run merge workflow shell steps against synthetic, paginated API responses."""

import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import textwrap
import unittest

from test_auto_format import formatter_actions
from test_flake_concurrency import expression_value, render
from test_flake_ci import VALIDATION_GATES, attempt_history

WORKFLOWS = Path(__file__).resolve().parents[1] / "workflows"
HEAD = "b" * 40
BASE = "a" * 40
INCREMENTAL = "update_flake_lock_action"
VALIDATED = {
    "VALIDATED_SHA": HEAD,
    "VALIDATED_BASE": BASE,
    "VALIDATED_BASE_REF": "main",
}


def step(workflow, name, field="run"):
    source = (WORKFLOWS / workflow).read_text()
    section = source.split(f"      - name: {name}\n", 1)[1]
    indent, block = re.split(rf"^([ ]+){field}: \|\n", section, maxsplit=1, flags=re.M)[
        1:
    ]
    return textwrap.dedent(re.split(rf"\n {{0,{len(indent)}}}\S", block, maxsplit=1)[0])


def check(name, conclusion="success"):
    return {"name": name, "status": "completed", "conclusion": conclusion}


# Use a shell function so each poll reads the next fixture without real sleeps.
FIXTURE = r"""
poll=0
sleep() { poll=$((poll+1)); test "$poll" -lt "$POLLS" || exit 66; }
gh() {
  local revision=$HEAD
  if [ -f "$poll-move" ]; then revision=$INITIAL; fi
  case "$*" in
    *"/workflows/"*"/runs?"*|*"/attempts/"*"/jobs?"*|*"/reviews?"*|*"/comments?"*)
      [[ " $* " == *" --paginate "* && " $* " == *" --slurp "* ]] || return 64 ;;
  esac
  case "$*" in
    "pr view "*)
      local suffix=""
      if [[ "$*" == *baseRefOid* ]]; then suffix=" $BASE"; fi
      if [ -f "$poll-base-move" ] && [ -f "$poll-validation-read" ]; then suffix=" $HEAD"; fi
      if [ ! -f first ]; then
        touch first
        echo "$INITIAL$suffix"
      elif [ -f "$poll-move" ] && [ ! -f "$poll-validation-read" ]; then
        echo "$INITIAL$suffix"
      else
        echo "$HEAD$suffix"
      fi ;;
    *--slurp*--jq*) return 64 ;;
    *"/contents/lib/physical-hosts.json?ref=$revision") cat "$poll-hosts" ;;
    *"/workflows/validate-config.yml/runs?head_sha=$revision&"*)
      if [ -f "$poll-validation-read" ] && [ -f "$poll-retry" ]; then
        cat "$poll-retry"
      else
        touch "$poll-validation-read"
        cat "$poll-validation"
      fi ;;
    *"/workflows/flake-check.yml/runs?head_sha=$revision&"*)
      if [ -f "$poll-read" ] && [ -f "$poll-updated" ]; then
        cat "$poll-updated"
      else
        touch "$poll-read"
        cat "$poll-runs"
      fi ;;
    *"/actions/runs/"*"/attempts/"*"/jobs?"*)
      path="$*"
      path=${path#*/actions/runs/}
      cat "$poll-${path%%/jobs*}" ;;
    *"/reviews?"*) cat "0-reviews" ;;
    *"/reviews/7/comments?"*) cat "0-comments" ;;
    *"/pulls/42") cat "0-pr" ;;
    "pr merge "*) echo "gh $*" ;;
    *) echo "Unexpected gh call: $*" >&2; return 65 ;;
  esac
}
"""


def execute(script, *polls, initial=HEAD, env=None):
    with tempfile.TemporaryDirectory() as scratch:
        root = Path(scratch)
        for index, poll in enumerate(polls):
            for key, value in poll.items():
                path = root / f"{index}-{key}"
                path.parent.mkdir(parents=True, exist_ok=True)
                if key in ("runs", "updated", "validation", "retry"):
                    runs = value["workflow_runs"]
                    total = value.get("total_count", len(runs))
                    value = [
                        {"workflow_runs": runs[i : i + 100], "total_count": total}
                        for i in range(0, len(runs) or 1, 100)
                    ]
                path.write_text(json.dumps(value))
        output = root / "output"
        result = subprocess.run(
            ["bash", "-e", "-c", FIXTURE + script],
            cwd=root,
            env={
                "PATH": os.environ["PATH"],
                "GITHUB_WORKSPACE": str(WORKFLOWS.parents[1]),
                "GITHUB_REPOSITORY": "owner/config",
                "GITHUB_STEP_SUMMARY": str(root / "summary"),
                "GITHUB_OUTPUT": str(output),
                "PR_NUMBER": "42",
                "REPO": "owner/config",
                "PR": "42",
                "REVIEW_ID": "7",
                "REVIEW_SHA": HEAD,
                "INITIAL": initial,
                "HEAD": HEAD,
                "BASE": BASE,
                "POLLS": str(len(polls)),
                **(env or {}),
            },
            capture_output=True,
            text=True,
            timeout=10,
        )
        return result, output.read_text() if output.exists() else ""


LOCK = step("update-nix-lock.yml", "Wait for required checks before auto-merge")
COUNT = step("copilot-auto-merge.yml", "Count inline comments on this review")


def lock_history(key, **changes):
    history = attempt_history(head=HEAD, base=BASE, **changes)
    if key == "validation":
        history[0]["id"] = 20
        for run in history:
            run["display_title"] = f"Configuration Validation 42 @ {BASE}"
    return history


def snapshot(full="success", *, run=10, attempt=1, flake="success"):
    outcome = "success" if full == flake == "success" else "failure"
    latest = {
        "id": run,
        "head_sha": HEAD,
        "event": "pull_request",
        "pull_requests": [{"number": 42, "base": {"sha": BASE}}],
        "display_title": f"Flake Check 42 @ {BASE}",
        "run_started_at": "2026-12-20T10:00:00Z",
        "run_attempt": attempt,
        "status": "completed",
        "conclusion": outcome,
    }
    gates = [check("flake-check", flake), check("full-suite", full)]
    return {
        "runs": {
            "workflow_runs": [
                latest,
                dict(latest, id=run - 1, run_started_at="2026-12-20T09:00:00Z"),
            ]
        },
        f"{run}/attempts/{attempt}": [
            {"jobs": [check("classify"), gates[0]]},
            {"jobs": [gates[1]]},
        ],
        "hosts": ["one", "two"],
        "validation": {
            "workflow_runs": [
                dict(
                    latest,
                    id=20,
                    run_attempt=1,
                    conclusion="success",
                    display_title=f"Configuration Validation 42 @ {BASE}",
                    pull_requests=[{"number": 42, "base": {"sha": BASE}}],
                )
            ]
        },
        "20/attempts/1": [
            {"jobs": [check("discover-hosts")]},
            {"jobs": [check("validate (one)"), check("validate (two)")]},
        ],
    }


class MergeChecksTests(unittest.TestCase):
    def test_lock_rechecks_lower_id_retries_in_both_workflows(self):
        for key, recheck, failure in (
            ("runs", "updated", "did not pass both required gates"),
            ("validation", "retry", "host validation jobs failed"),
        ):
            for outcome in ("failure", "success"):
                with self.subTest(key=key, outcome=outcome):
                    first = snapshot(run=8)
                    retry = snapshot(run=8)
                    history = lock_history(key, conclusion=outcome)
                    if outcome == "success":
                        history[0]["conclusion"] = "failure"
                    retry[key] = {"workflow_runs": history}
                    retry["7/attempts/2"] = retry[
                        "8/attempts/1" if key == "runs" else "20/attempts/1"
                    ]
                    first[recheck] = retry[key]
                    result, output = execute(LOCK, first, retry)
                    self.assertEqual(
                        result.stdout.count("Flake Check suite="), 2, result.stderr
                    )
                    if outcome == "failure":
                        self.assertEqual(result.returncode, 1, result.stderr)
                        self.assertIn(failure, result.stderr)
                        self.assertEqual(output, "")
                    else:
                        self.assertEqual(result.returncode, 0, result.stderr)
                        self.assertIn(f"validated-sha={HEAD}\n", output)

    def test_lock_waits_for_pending_or_uncertain_retry(self):
        for key in ("runs", "validation"):
            for change in (
                dict(status="queued", conclusion=None, run_started_at=None),
                dict(status="in_progress", conclusion=None),
                dict(run_started_at=None),
                dict(run_started_at="2026-12-20T10:00:00Z"),
            ):
                with self.subTest(key=key, change=change):
                    first = snapshot(run=8)
                    first[key] = {"workflow_runs": lock_history(key, **change)}
                    result, output = execute(LOCK, first, snapshot("failure"))
                    self.assertEqual(result.returncode, 1, result.stderr)
                    self.assertIn("did not pass both required gates", result.stderr)
                    self.assertEqual(output, "")

    def test_lock_waits_for_incomplete_evidence_in_poll_and_queue(self):
        result, output = execute(LOCK, snapshot())
        self.assertEqual(result.returncode, 0, result.stderr)
        validated = dict(line.split("=", 1) for line in output.splitlines())
        env = {
            "PR_SHA": HEAD,
            "PR_BASE": BASE,
            "FLAKE_ATTEMPT": validated["flake-attempt"],
            "HOST_ATTEMPT": validated["host-attempt"],
        }
        decision = step(
            "update-nix-lock.yml", "Enable auto-merge for the validated lock PR"
        )
        _, live = self.lock_pr(INCREMENTAL)
        for key in ("runs", "validation"):
            for field, value, active in (
                ("display_title", None, False),
                ("display_title", "Legacy PR title", True),
                ("pull_requests", None, True),
                ("pull_requests", [], False),
                ("pull_requests", [{"number": 42}], False),
            ):
                with self.subTest(key=key, field=field, value=value):
                    history = snapshot()
                    runs = history[key]["workflow_runs"]
                    retry = dict(
                        runs[0],
                        id=7,
                        run_attempt=2,
                        conclusion="failure",
                        run_started_at="2026-12-20T11:00:00Z",
                    )
                    if active:
                        retry.update(status="in_progress", conclusion=None)
                    if value is None:
                        del retry[field]
                    else:
                        retry[field] = value
                    runs.append(retry)
                    result, output = execute(LOCK, history)
                    self.assertEqual(result.returncode, 66, result.stderr)
                    self.assertIn("=pending", result.stdout)
                    self.assertEqual(output, "")
                    result, _ = execute(decision, live | history, env=env)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertNotIn("gh pr merge", result.stdout)

                    # A later confirmed success can settle the same history.
                    retry.update(status="completed", conclusion="failure")
                    runs[0]["run_started_at"] = "2026-12-20T12:00:00Z"
                    result, output = execute(LOCK, history)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertIn(f"validated-sha={HEAD}\n", output)

    def test_lock_ignores_higher_ids_from_other_snapshots(self):
        for key in ("runs", "validation"):
            for number, base in ((43, BASE), (42, "c" * 40)):
                with self.subTest(key=key, number=number, base=base):
                    current = snapshot()
                    runs = current[key]["workflow_runs"]
                    name = (
                        "Configuration Validation"
                        if key == "validation"
                        else "Flake Check"
                    )
                    runs.append(
                        dict(
                            runs[0],
                            id=30,
                            conclusion="failure",
                            run_started_at="2026-12-20T11:00:00Z",
                            display_title=f"{name} {number} @ {base}",
                            pull_requests=[dict(number=number, base=dict(sha=base))],
                        )
                    )
                    result, output = execute(LOCK, current)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertIn(f"validated-sha={HEAD}\n", output)

    def test_host_workflow_records_the_original_pr_and_base(self):
        source = (WORKFLOWS / "validate-config.yml").read_text()
        template = re.search(r"^run-name: (.+)$", source, re.M)
        self.assertIsNotNone(template)
        pr = {"number": 42, "base": {"sha": BASE}, "head": {"sha": HEAD}}
        context = {"github": {"event": {"pull_request": pr}, "sha": "c" * 40}}
        self.assertEqual(
            render(template[1], context), f"Configuration Validation 42 @ {BASE}"
        )
        trigger = source.split("  pull_request:\n")[1].split("  push:\n")[0]
        actions = re.search(r"types: \[([^]]+)\]", trigger)[1].split(", ")
        self.assertTrue(
            {"opened", "synchronize", "reopened", "ready_for_review"} <= set(actions)
        )
        self.assertIn("branches: [main]", trigger)
        self.assertIn('- "flake.lock"', trigger)

    def test_lock_waits_for_host_evidence_from_the_current_pr_event(self):
        old = "c" * 40
        history = snapshot()
        host = history["validation"]["workflow_runs"][0]
        host["run_started_at"] = "2026-12-20T08:00:00Z"
        association = host["pull_requests"][0]["base"]
        association["sha"] = old
        self.assertEqual(execute(LOCK, history)[1], "")

        # Only the native PR association follows the moving base. The successful
        # attempt and its jobs still belong to the original event.
        original_title = f"Configuration Validation 42 @ {old}"
        host["display_title"] = original_title
        self.assertEqual(execute(LOCK, history)[1], "")
        association["sha"] = BASE
        for title in (
            original_title,
            f"Configuration Validation 43 @ {BASE}",
            f"Flake Check 42 @ {BASE}",
            "Legacy PR title",
            None,
        ):
            with self.subTest(title=title):
                if title is None:
                    del host["display_title"]
                else:
                    host["display_title"] = title
                result, output = execute(LOCK, history)
                self.assertIn(
                    "suite=success, Configuration Validation matrix=pending",
                    result.stdout,
                )
                self.assertEqual(output, "")

        host["display_title"] = original_title
        fresh = snapshot()
        runs = fresh["validation"]["workflow_runs"]
        runs[0]["id"] = 21
        runs.append(host)
        fresh["21/attempts/1"] = fresh["20/attempts/1"]
        result, output = execute(LOCK, history, fresh)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(f"validated-sha={HEAD}\nvalidated-base={BASE}\n", output)
        outputs = dict(line.split("=", 1) for line in output.splitlines())
        self.assertEqual(json.loads(outputs["host-attempt"])["id"], 21)

    def test_lock_discards_success_when_only_the_base_changes(self):
        first = snapshot()
        first["base-move"] = True
        result, output = execute(LOCK, first, snapshot("failure"))
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertEqual(output, "")

    def test_lock_rejects_truncated_run_history(self):
        for key in ("runs", "validation"):
            with self.subTest(key=key):
                first = snapshot()
                history = first[key]
                history["total_count"] = 101
                runs = history["workflow_runs"]
                older = dict(
                    runs[0], pull_requests=[], run_started_at="2026-12-20T08:00:00Z"
                )
                runs.extend(
                    dict(older, id=i) for i in range(1000, 1000 + (100 - len(runs)))
                )
                result, output = execute(LOCK, first, first)
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertIn("Incomplete workflow run history", result.stderr)
                self.assertEqual(output, "")

                runs.append(dict(older, id=1))
                result, output = execute(LOCK, first)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn(f"validated-sha={HEAD}\n", output)

                runs[-1]["id"] = runs[0]["id"]
                result, output = execute(LOCK, first)
                self.assertIn("Incomplete workflow run history", result.stderr)
                self.assertEqual(output, "")

    def test_lock_reads_both_pages_on_the_moved_head(self):
        result, output = execute(LOCK, snapshot(), initial="a" * 40)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(f"validated-sha={HEAD}\n", output)

    def test_head_change_during_validation_discards_both_terminal_outcomes(self):
        old = "a" * 40
        for outcome in ("cancelled", "success"):
            with self.subTest(outcome=outcome):
                stale = snapshot()
                stale["move"] = True
                for key in ("runs", "validation"):
                    for run in stale[key]["workflow_runs"]:
                        run["head_sha"] = old
                stale["20/attempts/1"][1]["jobs"][0]["conclusion"] = outcome
                result, output = execute(LOCK, stale, snapshot(run=11), initial=old)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn(f"validated-sha={HEAD}\n", output)

    def test_gate_substrings_are_not_required_checks(self):
        partial = snapshot()
        partial["10/attempts/1"][0]["jobs"][1]["name"] = "old-flake-check"
        partial["10/attempts/1"][1]["jobs"][0]["name"] = "full-suite-summary"
        result, output = execute(LOCK, partial)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertEqual(output, "")

    def test_successful_run_still_requires_every_validation_gate(self):
        for gate in VALIDATION_GATES:
            for outcome in ("missing", "failure"):
                with self.subTest(gate=gate, outcome=outcome):
                    partial = snapshot()
                    jobs = [check(name) for name in VALIDATION_GATES - {gate}]
                    if outcome != "missing":
                        jobs.append(check(gate, outcome))
                    partial["10/attempts/1"] = [{"jobs": jobs}]
                    result, output = execute(LOCK, partial)
                    self.assertEqual(result.returncode, 1, result.stderr)
                    self.assertIn("did not pass both required gates", result.stderr)
                    self.assertEqual(output, "")

    def test_failed_second_page_gate_blocks_merge(self):
        result, output = execute(LOCK, snapshot("failure"))
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("did not pass both required gates", result.stderr)
        self.assertEqual(output, "")

    def test_non_pr_runs_and_other_prs_cannot_supply_lock_gates(self):
        for change in (
            {"event": "workflow_dispatch"},
            {"pull_requests": [{"number": 43}]},
        ):
            with self.subTest(change=change):
                first = snapshot()
                for run in first["runs"]["workflow_runs"]:
                    run.update(change)
                result, output = execute(LOCK, first, snapshot("failure", run=11))
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertEqual(output, "")

    def test_superseded_failure_waits_for_the_new_attempt(self):
        superseded = snapshot("cancelled")
        retry = snapshot(attempt=2)
        superseded["updated"] = retry["runs"]
        result, output = execute(LOCK, superseded, retry)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(f"validated-sha={HEAD}\n", output)

    def test_cancelled_latest_run_cannot_borrow_an_older_success(self):
        latest = snapshot()
        latest["runs"]["workflow_runs"][0]["conclusion"] = "cancelled"
        latest["9/attempts/1"] = latest["10/attempts/1"]
        result, output = execute(LOCK, latest)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertEqual(output, "")

    def test_latest_attempt_cannot_borrow_a_gate_from_an_older_attempt(self):
        partial = snapshot(attempt=2)
        partial["10/attempts/2"][1]["jobs"].clear()
        result, output = execute(LOCK, partial)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("did not pass both required gates", result.stderr)
        self.assertEqual(output, "")

    def test_incomplete_or_duplicate_host_matrix_cannot_authorize_merge(self):
        for hosts in (["one"], ["one", "one"], ["one", "two", "two"]):
            with self.subTest(hosts=hosts):
                partial = snapshot()
                partial["20/attempts/1"][1]["jobs"] = [
                    check(f"validate ({name})") for name in hosts
                ]
                result, output = execute(LOCK, partial)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(output, "")

    def test_pending_or_superseded_validation_waits_for_the_complete_retry(self):
        pending = snapshot()
        pending["20/attempts/1"][1]["jobs"][0].update(
            status="in_progress", conclusion=None
        )
        superseded = snapshot()
        retry = snapshot()
        retry["validation"]["workflow_runs"][0]["run_attempt"] = 2
        retry["20/attempts/2"] = retry.pop("20/attempts/1")
        superseded["retry"] = retry["validation"]
        for first in (pending, superseded):
            with self.subTest(first=first):
                self.assertEqual(execute(LOCK, first)[1], "")
                result, output = execute(LOCK, first, retry)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn(f"validated-sha={HEAD}\n", output)

    def test_validation_cannot_mix_runs_or_revisions(self):
        for field in ("id", "head_sha"):
            partial = snapshot()
            latest = partial["validation"]["workflow_runs"][0]
            partial["validation"]["workflow_runs"].append(
                dict(latest, id=19, run_started_at="2026-12-20T09:00:00Z")
            )
            partial["19/attempts/1"] = partial["20/attempts/1"]
            if field == "head_sha":
                latest[field] = "a" * 40
                partial["validation"]["workflow_runs"].pop()
            else:
                partial["20/attempts/1"] = [{"jobs": [check("discover-hosts")]}]
            self.assertEqual(execute(LOCK, partial)[1], "")

    def test_failed_host_on_second_page_blocks_merge(self):
        failed = snapshot()
        failed["20/attempts/1"][1]["jobs"][1]["conclusion"] = "failure"
        result, output = execute(LOCK, failed)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("host validation jobs failed", result.stderr)
        self.assertEqual(output, "")

    def test_only_request_uses_trusted_code_and_merge_uses_review_sha(self):
        source = (WORKFLOWS / "copilot-auto-merge.yml").read_text()
        gate, rest = source.split("\n  request-full:\n")
        request, merge = rest.split("\n  merge:\n")
        self.assertNotIn(": write", gate)
        self.assertIn("actions: write", request)
        self.assertIn("ref: refs/heads/main", request)
        self.assertNotIn("contents: write", request)
        self.assertNotIn("pull-requests: write", request)
        self.assertNotIn("actions: write", merge)
        self.assertNotIn("actions/checkout", merge)
        self.assertIn("REVIEW_SHA: ${{ github.event.review.commit_id }}", merge)

    def test_request_and_merge_jobs_bind_the_original_target(self):
        for workflow, job, head in (
            ("auto-format", "auto-merge", "needs.format.outputs.formatted-sha"),
            ("copilot-auto-merge", "merge", "github.event.review.commit_id"),
        ):
            with self.subTest(workflow=workflow):
                source = (WORKFLOWS / f"{workflow}.yml").read_text()
                request, merge = source.split("\n  request-full:\n")[1].split(
                    f"\n  {job}:\n"
                )
                helper = request.split("      - name: Request full validation")[1]
                self.assertIn("id: full-suite", helper)
                self.assertIn("run: bash .github/scripts/request-full-suite.sh", helper)
                for field, output, event in (
                    ("SHA", "requested-sha", head),
                    ("BASE", "requested-base", "github.event.pull_request.base.sha"),
                    (
                        "BASE_REF",
                        "requested-base-ref",
                        "github.event.pull_request.base.ref",
                    ),
                ):
                    self.assertIn(f"EXPECTED_{field}: ${{{{ {event} }}}}", helper)
                    self.assertIn(
                        f"{output}: ${{{{ steps.full-suite.outputs.{output} }}}}",
                        request,
                    )
                    self.assertIn(
                        f"VALIDATED_{field}: ${{{{ needs.request-full.outputs.{output} }}}}",
                        merge,
                    )

    def review_actions(
        self,
        *,
        clean=True,
        live=HEAD,
        prior=False,
        supersede="",
        disable_error=False,
        auto_merge=None,
        branch="feature",
        pr_change=None,
        evidence=None,
        review_state="COMMENTED",
    ):
        review, original = self.lock_pr(branch)
        review["state"] = review_state
        script = step(
            "copilot-auto-merge.yml",
            "Apply the latest review and update status",
            "script",
        )
        fixture = """
            const review = JSON.parse(process.env.REVIEW);
            const pull_request = JSON.parse(process.env.ORIGINAL);
            const live = {...pull_request, ...JSON.parse(process.env.PR_CHANGE)};
            const context = {
              repo: {owner: 'owner', repo: 'config'}, issue: {number: 42}, payload: {review, pull_request},
            };
            let listedComments = false;
            const exec = {exec: async (cmd, args) => {
              console.log([cmd, ...args].join(' '));
              return Number(process.env.DISABLE_ERROR);
            }};
            const github = {
              paginate: async (method, params) => {
                if (method === 'reviews') {
                  if (params.pull_number !== 42) throw Error('wrong PR');
                  const reviews = [
                    review,
                    {...review, id: 9, commit_id: 'c'.repeat(40)},
                    {...review, id: 10, state: 'PENDING', submitted_at: null},
                  ];
                  if (process.env.SUPERSEDE === 'before' ||
                      (process.env.SUPERSEDE === 'during' && listedComments)) {
                    reviews.push({...review, id: 11});
                  }
                  reviews.push({...review, id: 12, user: {id: 99, type: 'User'}});
                  return reviews;
                }
                listedComments = true;
                return process.env.PRIOR ? [{id: 1, user: {id: 41898282}, body: '🤖 **Copilot review status**'}] : [];
              },
              rest: {
                pulls: {
                  listReviews: 'reviews',
                  get: async () => ({data: {
                    ...live,
                    auto_merge: process.env.AUTO_MERGE === '"unknown"'
                      ? undefined : JSON.parse(process.env.AUTO_MERGE),
                    head: {
                      ...live.head,
                      sha: process.env.SUPERSEDE === 'head' || listedComments
                        ? process.env.LIVE : live.head.sha,
                  }}}),
                },
                issues: {
                  listComments: 'comments',
                  createComment: async () => console.log('create'),
                  updateComment: async () => console.log('update'),
                },
              },
            };
        """
        result = subprocess.run(
            ["node", "-e", fixture + "(async () => {\n" + script + "\n})();"],
            env={
                "PATH": os.environ["PATH"],
                "REVIEW_SHA": HEAD,
                "GITHUB_REPOSITORY": "owner/config",
                "CLEAN": "true" if clean else "false",
                "INLINE_COUNT": "0" if clean else "1",
                "LIVE": live,
                "PRIOR": "yes" if prior else "",
                "SUPERSEDE": supersede,
                "REVIEW": json.dumps(review),
                "ORIGINAL": json.dumps(original["pr"]),
                "PR_CHANGE": json.dumps(pr_change or {}),
                **(VALIDATED if evidence is None else evidence),
                "DISABLE_ERROR": str(int(disable_error)),
                "AUTO_MERGE": json.dumps(auto_merge),
            },
            check=True,
            capture_output=True,
            text=True,
            timeout=10,
        )
        return result.stdout.splitlines()

    def test_queued_enable_requires_current_open_pr_and_request_outputs(self):
        _, original = self.lock_pr("feature")
        head = original["pr"]["head"]
        formatter = step("auto-format.yml", "Enable auto-merge for formatted PR")
        enable = f"gh pr merge 42 --repo owner/config --auto --merge --match-head-commit {HEAD}"

        def check_both(change, evidence, expected):
            live = original | {"pr": original["pr"] | change}
            result, _ = execute(
                formatter, live, env={"HEAD_REF": "feature", **evidence}
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            for workflow, actions in (
                ("copilot", self.review_actions(pr_change=change, evidence=evidence)),
                ("formatter", result.stdout.splitlines()),
            ):
                with self.subTest(workflow=workflow):
                    self.assertEqual(
                        [line for line in actions if line.startswith("gh ")], expected
                    )

        check_both({}, VALIDATED, [enable])
        for change in (
            dict(base=dict(ref="other", sha=BASE)),
            dict(base=dict(ref="main", sha="c" * 40)),
            dict(base=dict(ref="other", sha="c" * 40)),
            dict(base={}),
            dict(draft=True),
            dict(state="closed"),
            dict(head=dict(head, sha=BASE)),
            dict(head=dict(head, repo={"full_name": "fork/config"})),
        ):
            with self.subTest(change=change):
                check_both(change, VALIDATED, [])
        for field in VALIDATED:
            with self.subTest(missing=field):
                check_both({}, VALIDATED | {field: ""}, [])
        # An older request helper on main may still return only the SHA.
        check_both({}, {"VALIDATED_SHA": HEAD}, [])

    def test_disable_is_independent_of_validation_and_target(self):
        actions = self.review_actions(
            clean=False, evidence={}, pr_change={"base": {"ref": "other", "sha": BASE}}
        )
        self.assertEqual(
            actions, ["gh pr merge 42 --repo owner/config --disable-auto", "create"]
        )

    def test_failed_disable_requires_explicit_confirmation(self):
        self.assertIn("create", self.review_actions(clean=False, disable_error=True))
        for state in ({"merge_method": "merge"}, "unknown"):
            with (
                self.subTest(state=state),
                self.assertRaises(subprocess.CalledProcessError),
            ):
                self.review_actions(clean=False, disable_error=True, auto_merge=state)

    def test_only_the_incremental_updater_can_enable_after_validation(self):
        failed = snapshot()
        failed["20/attempts/1"][1]["jobs"][0]["conclusion"] = "failure"
        for review_first in (True, False):
            with self.subTest(review_first=review_first):
                if review_first:
                    self.assertEqual(
                        self.review_actions(branch=INCREMENTAL), ["create"]
                    )
                result, output = execute(LOCK, failed)
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertEqual(output, "")
                if not review_first:
                    self.assertEqual(
                        self.review_actions(branch=INCREMENTAL), ["create"]
                    )
                self.assertEqual(formatter_actions(HEAD, branch=INCREMENTAL), [])

        monthly = "update_flake_lock_recreate_action"
        self.assertIn("--auto", self.review_actions(branch=monthly)[0])
        self.assertIn("--auto", formatter_actions(HEAD, branch=monthly)[0])

    def lock_pr(self, branch):
        review = {
            "id": 7,
            "user": {
                "id": 42,
                "type": "Bot",
                "login": "copilot-pull-request-reviewer[bot]",
            },
            "commit_id": HEAD,
            "state": "COMMENTED",
            "submitted_at": "2026-01-01T00:00:00Z",
        }
        live = dict(
            reviews=[
                [dict(review, id=6)],
                [review, dict(review, id=8, commit_id=BASE)],
            ],
            comments=[[], []],
            pr=dict(
                state="open",
                draft=False,
                base=dict(sha=BASE, ref="main"),
                head=dict(sha=HEAD, ref=branch, repo=dict(full_name="owner/config")),
            ),
        )

        return review, live

    def test_monthly_merge_only_runs_for_changed_pr_in_its_queue(self):
        source = (WORKFLOWS / "update-nix-lock-recreate.yml").read_text()
        create, merge = source.split("\n  auto-merge:\n")
        self.assertNotIn("gh pr merge", create)
        self.assertIn("needs: recreate-lockfile", merge)
        for key, output in (
            ("pr-number", "number"),
            ("pr-sha", "head-sha"),
            ("operation", "operation"),
        ):
            self.assertIn(
                f"{key}: ${{{{ steps.create-pull-request.outputs.pull-request-{output} }}}}",
                create,
            )
        self.assertIn(
            "group: auto-merge-${{ needs.recreate-lockfile.outputs.pr-number }}", merge
        )
        self.assertIn("queue: max", merge)
        self.assertIn(
            "PR_NUMBER: ${{ needs.recreate-lockfile.outputs.pr-number }}", merge
        )
        self.assertIn("PR_SHA: ${{ needs.recreate-lockfile.outputs.pr-sha }}", merge)
        condition = merge.split("    if: |\n")[1].split("    concurrency:")[0]
        condition = " ".join(condition.split()).replace("-", "_")
        for operation in ("created", "updated", "none", "closed", ""):
            outputs = {"operation": operation, "pr_number": "42", "pr_sha": HEAD}
            needs = {"recreate_lockfile": {"outputs": outputs}}
            self.assertEqual(
                expression_value(condition, {"needs": needs}),
                operation in ("created", "updated"),
            )

    def test_review_states_permitting_auto_merge_are_consistent(self):
        result, output = execute(LOCK, snapshot())
        self.assertEqual(result.returncode, 0, result.stderr)
        validated = dict(line.split("=", 1) for line in output.splitlines())
        workflows = (
            (
                "auto-format.yml",
                "Enable auto-merge for formatted PR",
                "feature",
                {"HEAD_REF": "feature", **VALIDATED},
            ),
            (
                "update-nix-lock-recreate.yml",
                "Enable auto-merge for recreate lockfile PR",
                "update_flake_lock_recreate_action",
                {"PR_SHA": HEAD},
            ),
            (
                "update-nix-lock.yml",
                "Enable auto-merge for the validated lock PR",
                INCREMENTAL,
                {
                    "PR_SHA": HEAD,
                    "PR_BASE": BASE,
                    "FLAKE_ATTEMPT": validated["flake-attempt"],
                    "HOST_ATTEMPT": validated["host-attempt"],
                },
            ),
        )
        for state, allowed in (
            ("COMMENTED", True),
            ("APPROVED", True),
            ("DISMISSED", False),
            ("CHANGES_REQUESTED", False),
        ):
            with self.subTest(workflow="copilot", state=state):
                actions = self.review_actions(review_state=state)
                self.assertEqual(any("--auto" in action for action in actions), allowed)
            for workflow, name, branch, env in workflows:
                with self.subTest(workflow=workflow, state=state):
                    review, live = self.lock_pr(branch)
                    review["state"] = state
                    result, _ = execute(
                        step(workflow, name), live | snapshot(), env=env
                    )
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertEqual("--auto" in result.stdout, allowed)

    def test_monthly_merge_respects_later_review_and_moved_head(self):
        decision = step(
            "update-nix-lock-recreate.yml", "Enable auto-merge for recreate lockfile PR"
        )
        review, live = self.lock_pr("update_flake_lock_recreate_action")

        def actions(**changes):
            result, _ = execute(decision, live | changes, env={"PR_SHA": HEAD})
            self.assertEqual(result.returncode, 0, result.stderr)
            return [
                line for line in result.stdout.splitlines() if line.startswith("gh ")
            ]

        enable = f"gh pr merge 42 --repo owner/config --auto --merge --match-head-commit {HEAD}"
        self.assertEqual(actions(), [enable])
        self.assertEqual(actions(reviews=[[]]), [enable])
        self.assertEqual(actions(comments=[[], [{"id": 1}]]), [])
        self.assertEqual(
            actions(reviews=[[review], [dict(review, id=8, state="DISMISSED")]]), []
        )
        for change in (
            dict(draft=True),
            dict(state="closed"),
            dict(base=dict(ref="other")),
            dict(head=dict(live["pr"]["head"], sha=BASE)),
            dict(head=dict(live["pr"]["head"], ref=INCREMENTAL)),
        ):
            self.assertEqual(actions(pr=live["pr"] | change), [])
        for key in ("reviews", "comments"):
            result, _ = execute(decision, live | {key: [None]}, env={"PR_SHA": HEAD})
            self.assertNotEqual(result.returncode, 0)
            self.assertNotIn("gh pr merge", result.stdout)

    def test_lock_final_decision_rechecks_review_and_validation_in_the_queue(self):
        source = (WORKFLOWS / "update-nix-lock.yml").read_text()
        poll, merge = source.split("\n  auto-merge:\n")
        self.assertNotIn("gh pr merge", poll)
        self.assertIn(
            "group: auto-merge-${{ needs.lockfile.outputs.pr-number }}", merge
        )
        self.assertIn("queue: max", merge)
        self.assertIn("needs: lockfile", merge)
        self.assertIn("if: needs.lockfile.outputs.validated-sha != ''", merge)
        result, output = execute(LOCK, snapshot())
        self.assertEqual(result.returncode, 0, result.stderr)
        outputs = dict(line.split("=", 1) for line in output.splitlines())
        env = {}
        for key, value in re.findall(
            r"^ +([A-Z_]+): \$\{\{ needs\.lockfile\.outputs\.([\w-]+) \}\}", merge, re.M
        ):
            if key == "PR_NUMBER":
                self.assertEqual(value, "pr-number")
                self.assertIn(
                    "pr-number: ${{ steps.update-flake-lock.outputs.pull-request-number }}",
                    poll,
                )
            else:
                self.assertIn(
                    f"{value}: ${{{{ steps.required-checks.outputs.{value} }}}}", poll
                )
                env[key] = outputs[value]
        decision = step(
            "update-nix-lock.yml", "Enable auto-merge for the validated lock PR"
        )
        review, live = self.lock_pr(INCREMENTAL)
        live.update(snapshot())

        def actions(**changes):
            result, _ = execute(decision, live | changes, env=env)
            self.assertEqual(result.returncode, 0, result.stderr)
            return [
                line for line in result.stdout.splitlines() if line.startswith("gh ")
            ]

        enable = f"gh pr merge 42 --repo owner/config --auto --merge --match-head-commit {HEAD}"
        disable = "gh pr merge 42 --repo owner/config --disable-auto"
        self.assertEqual(actions(reviews=[[]]), [enable])
        self.assertEqual(actions(), [enable])
        self.assertEqual(actions(reviews=[[dict(review, state="DISMISSED")]]), [])
        for payload in ({"reviews": []}, {"comments": []}):
            result, _ = execute(decision, live | payload, env=env)
            self.assertNotEqual(result.returncode, 0)
            self.assertNotIn("gh pr merge", result.stdout)
        # Whichever writer runs last, a commented review leaves auto-merge off.
        blocked = self.review_actions(clean=False, branch=INCREMENTAL)
        self.assertEqual(actions() + blocked, [enable, disable, "create"])
        self.assertEqual(
            blocked + actions(comments=[[], [{"id": 1}]]), [disable, "create"]
        )

        for change in (
            dict(draft=True),
            dict(state="closed"),
            dict(base=dict(sha=HEAD, ref="main")),
            dict(head=dict(live["pr"]["head"], sha=BASE)),
        ):
            self.assertEqual(actions(pr=live["pr"] | change), [])
        for key in ("runs", "validation"):
            retry = snapshot()[key]
            retry["workflow_runs"][0]["run_attempt"] += 1
            self.assertEqual(actions(**{key: retry}), [])
        # The same successful host attempt must still prove its event base
        # after waiting in the queue, even with a matching live association.
        stale = snapshot()["validation"]
        stale["workflow_runs"][0]["display_title"] = (
            f"Configuration Validation 42 @ {'c' * 40}"
        )
        self.assertEqual(actions(validation=stale), [])
        del live["reviews"]
        result, _ = execute(decision, live, env=env)
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("gh pr merge", result.stdout)

    def test_merge_jobs_queue_together_per_pr(self):
        for workflow, job in (
            ("auto-format", "auto-merge"),
            ("copilot-auto-merge", "merge"),
        ):
            source = (WORKFLOWS / f"{workflow}.yml").read_text()
            merge = source.split(f"\n  {job}:\n")[1].split("    steps:")[0]
            self.assertIn(
                "group: auto-merge-${{ github.event.pull_request.number }}", merge
            )
            self.assertIn("queue: max", merge)

    def test_commented_review_can_disable_while_clean_review_waits(self):
        source = (WORKFLOWS / "copilot-auto-merge.yml").read_text()
        gate, rest = source.split("\n  request-full:\n")
        request, merge = rest.split("\n  merge:\n")
        # A later human submission must not displace a pending Copilot review.
        self.assertNotRegex(gate, r"(?m)^ *concurrency:")
        self.assertIn("    if: needs.gate.outputs.clean == 'true'\n", request)

        # A review with comments skips its own request and must still be able
        # to disable auto-merge while the older request is running.
        condition = merge.split("    if: |\n")[1].split("    permissions:")[0]
        condition = " ".join(condition.split()).replace("request-full", "request_full")
        needs = {
            "gate": {"result": "success", "outputs": {"clean": "false"}},
            "request_full": {"result": "skipped"},
        }
        self.assertTrue(
            expression_value(
                condition.replace("cancelled()", "cancelled"),
                {"needs": needs, "cancelled": False},
            )
        )
        self.assertEqual(
            self.review_actions(clean=False),
            ["gh pr merge 42 --repo owner/config --disable-auto", "create"],
        )
        # When validation returns, the clean review is no longer current.
        self.assertEqual(self.review_actions(clean=True, supersede="before"), [])

    def test_formatter_and_review_leave_auto_merge_disabled_in_either_order(self):
        enable = f"gh pr merge 42 --repo owner/config --auto --merge --match-head-commit {HEAD}"
        disable = "gh pr merge 42 --repo owner/config --disable-auto"
        before = formatter_actions(HEAD) + self.review_actions(clean=False)
        self.assertEqual(before, [enable, disable, "create"])
        after = self.review_actions(clean=False) + formatter_actions(
            HEAD, reviewed=True
        )
        self.assertEqual(after, [disable, "create"])
        self.assertEqual(formatter_actions(HEAD, reviewed=True, clean=True), [enable])

    def test_newer_review_on_same_commit_blocks_stale_merge_and_comment(self):
        for clean in (True, False):
            with self.subTest(clean=clean):
                self.assertEqual(
                    self.review_actions(clean=clean, supersede="before"), []
                )

    def test_changed_head_prevents_both_merge_actions(self):
        for clean in (True, False):
            self.assertEqual(
                self.review_actions(clean=clean, live="c" * 40, supersede="head"), []
            )

    def test_current_review_alone_can_change_auto_merge_and_post_status(self):
        for clean in (True, False):
            flags = (
                f"--auto --merge --match-head-commit {HEAD}"
                if clean
                else "--disable-auto"
            )
            merge = f"gh pr merge 42 --repo owner/config {flags}"
            for prior in (True, False):
                with self.subTest(clean=clean, prior=prior):
                    self.assertEqual(
                        self.review_actions(clean=clean, prior=prior),
                        [merge, "update" if prior else "create"],
                    )
                    for change in ({"live": "c" * 40}, {"supersede": "during"}):
                        self.assertEqual(
                            self.review_actions(clean=clean, prior=prior, **change),
                            [merge],
                        )

    def test_review_pages_must_distinguish_empty_from_missing(self):
        review, live = self.lock_pr("feature")
        valid = {"reviews": [[review]], "comments": [[]], "pr": live["pr"]}
        result, output = execute(COUNT, valid)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(output, "count=0\nclean=true\n")
        formatter = step("auto-format.yml", "Enable auto-merge for formatted PR")
        env = {**VALIDATED, "HEAD_REF": "feature"}
        for pages in ([], [None], [[], None], {}):
            with self.subTest(pages=pages):
                result, output = execute(COUNT, {"comments": pages})
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(output, "")
                for key in ("reviews", "comments"):
                    result, _ = execute(formatter, valid | {key: pages}, env=env)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertNotIn("gh pr merge", result.stdout)
        for reviews in ([[]], [[review]]):
            result, _ = execute(formatter, valid | {"reviews": reviews}, env=env)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("gh pr merge", result.stdout)

    def test_comments_api_failure_cannot_be_counted_as_clean(self):
        result, output = execute(COUNT, {})
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(output, "")

    def test_comment_on_second_page_blocks_auto_merge(self):
        result, output = execute(COUNT, {"comments": [[], [{"id": 1}]]})
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(output, "count=1\nclean=false\n")
