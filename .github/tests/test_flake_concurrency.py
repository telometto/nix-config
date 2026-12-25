"""Exercise native PR admission, classifier outputs and worker scheduling."""

import ast
import json
import os
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from test_flake_ci import VALIDATION_GATES, attempt_history, ci, classifier_outputs

WORKFLOW = Path(__file__).resolve().parents[1] / "workflows/flake-check.yml"
SOURCE = WORKFLOW.read_text()
HEAD = "a" * 40
BASE = "b" * 40


def expression_value(expression, context):
    """Evaluate the Boolean/context subset used by the concurrency expressions."""
    source = expression.replace("&&", " and ").replace("||", " or ")
    source = re.sub(r"!(?!=)", "not ", source).strip()

    def value(node):
        if isinstance(node, ast.Constant):
            return node.value
        if isinstance(node, ast.Name):
            return context[node.id]
        if (
            isinstance(node, ast.Call)
            and isinstance(node.func, ast.Name)
            and node.func.id == "always"
            and not node.args
        ):
            return True
        if isinstance(node, ast.Attribute):
            return (value(node.value) or {}).get(node.attr)
        if isinstance(node, ast.UnaryOp) and isinstance(node.op, ast.Not):
            return not value(node.operand)
        if isinstance(node, ast.BoolOp):
            for operand in node.values:
                result = value(operand)
                if isinstance(node.op, ast.And) and not result:
                    return result
                if isinstance(node.op, ast.Or) and result:
                    return result
            return result
        if isinstance(node, ast.Compare) and len(node.ops) == 1:
            equal = value(node.left) == value(node.comparators[0])
            if isinstance(node.ops[0], ast.Eq):
                return equal
            if isinstance(node.ops[0], ast.NotEq):
                return not equal
        raise AssertionError(f"Unsupported workflow expression: {ast.dump(node)}")

    return value(ast.parse(source, mode="eval").body)


def render(template, context):
    return re.sub(
        r"\$\{\{ (.*?) \}\}",
        lambda match: str(expression_value(match[1], context)),
        template,
    )


class FlakeConcurrencyTests(unittest.TestCase):
    def classify_pr(
        self,
        action,
        *,
        history=(),
        history_page=None,
        attempt=1,
        jobs=None,
        attempts=None,
        number=42,
        head=HEAD,
        source="owner/config",
    ):
        actions = re.search(r"pull_request:\n        types: \[([^]]+)\]", SOURCE)[1]
        self.assertIn(action, actions.split(", "))
        event = {
            "action": action,
            "number": number,
            "pull_request": {
                "number": number,
                "head": {"sha": head, "repo": {"full_name": source}},
                "base": {"sha": BASE},
            },
        }
        context = {
            "github": {
                "event": event,
                "event_name": "pull_request",
                "run_attempt": str(attempt),
                "repository": "owner/config",
                "sha": "c" * 40,
            },
            "inputs": {},
        }
        command = render(
            re.search(
                r"run: (python3 -B .github/scripts/flake_ci.py classify.*)", SOURCE
            )[1],
            context,
        )
        with tempfile.TemporaryDirectory() as scratch:
            root = Path(scratch)
            (root / "event").write_text(json.dumps(event))
            gh = root / "gh"
            gh.write_text(
                "#!"
                + sys.executable
                + """
import json,os,sys
path = sys.argv[2]
if '/workflows/flake-check.yml/runs?' in path: print(os.environ['RUNS'])
elif '/attempts/' in path and '/jobs?' in path:
    key = path.split('/runs/')[1].split('/jobs?')[0]
    attempts = json.loads(os.environ['ATTEMPTS'])
    print(json.dumps({'jobs': attempts[key]}) if attempts else os.environ['JOBS'])
else: sys.exit(64)
"""
            )
            gh.chmod(0o755)
            result = subprocess.run(
                command.split(),
                cwd=WORKFLOW.parents[2],
                env=os.environ
                | {
                    "PATH": f"{root}:{os.environ['PATH']}",
                    "GITHUB_EVENT_NAME": "pull_request",
                    "GITHUB_EVENT_PATH": str(root / "event"),
                    "GITHUB_OUTPUT": str(root / "output"),
                    "GITHUB_STEP_SUMMARY": "",
                    "GITHUB_REPOSITORY": "owner/config",
                    "GITHUB_RUN_ID": "10",
                    "GITHUB_RUN_ATTEMPT": str(attempt),
                    "EXPECTED_SHA": "",
                    "RUNS": json.dumps(
                        history_page
                        if history_page is not None
                        else {"workflow_runs": history, "total_count": len(history)}
                    ),
                    "ATTEMPTS": json.dumps(attempts),
                    "JOBS": json.dumps(
                        {
                            "jobs": jobs
                            if jobs is not None
                            else [
                                {"name": name, "conclusion": "success"}
                                for name in VALIDATION_GATES
                            ]
                        }
                    ),
                },
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            outputs = dict(
                line.split("=", 1)
                for line in (root / "output").read_text().splitlines()
            )
        context["needs"] = {
            "classify": {
                "result": "success",
                "outputs": classifier_outputs(SOURCE, outputs),
            }
        }
        return context

    def run_pr(self, action, **options):
        context = self.classify_pr(action, **options)
        github = context["github"]
        names = {
            render(name, context)
            for name in re.findall(r"^        name: (.+)$", SOURCE, re.M)
        }
        started = set()
        for worker, condition in re.findall(
            r"^    ([a-z]+):\n        needs: classify\n        if: (.+)$", SOURCE, re.M
        ):
            selected = expression_value(condition, context)
            if selected:
                started.add(worker)
            context["needs"][worker] = {"result": "success" if selected else "skipped"}
        if (
            github["event"]["pull_request"]["head"]["repo"]["full_name"]
            == "owner/config"
        ):
            self.assertEqual(
                ci.gate_errors(
                    context["needs"], require_full=True, attempt=github["run_attempt"]
                ),
                [],
            )
            self.assertEqual(names, VALIDATION_GATES)
        else:
            self.assertFalse(names & VALIDATION_GATES)
        group = render(re.search(r"^    group: (.+)$", SOURCE, re.M)[1], context)
        return (
            group,
            started,
            render(re.search(r"^run-name: (.+)$", SOURCE, re.M)[1], context),
        )

    def test_history_token_only_reaches_first_same_repository_pr_attempt(self):
        token = re.search(r"^ +GH_TOKEN: (.+)$", SOURCE, re.M)[1]
        for event, attempt, source, expected in (
            ("pull_request", "1", "owner/config", "token"),
            ("pull_request", "2", "owner/config", ""),
            ("pull_request", "1", "fork/config", ""),
            ("push", "1", "owner/config", ""),
            ("workflow_dispatch", "1", "owner/config", ""),
            ("schedule", "1", "owner/config", ""),
        ):
            with self.subTest(event=event, attempt=attempt, source=source):
                context = {
                    "github": {
                        "event_name": event,
                        "run_attempt": attempt,
                        "repository": "owner/config",
                        "event": {
                            "pull_request": {"head": {"repo": {"full_name": source}}}
                        },
                    },
                    "secrets": {"GITHUB_TOKEN": "token"},
                }
                self.assertEqual(render(token, context), expected)

    def test_ready_auto_merge_and_reopen_start_one_suite_but_retry_rebuilds(self):
        self.assertIn("    queue: max", SOURCE)
        self.assertNotIn("cancel-in-progress:", SOURCE)
        group, first, title = self.run_pr("ready_for_review")
        self.assertIn("grouped", first)
        run = {
            "id": 9,
            "event": "pull_request",
            "head_sha": HEAD,
            "display_title": title,
            "run_attempt": 1,
            "status": "completed",
            "conclusion": "success",
        }
        builds = [first]
        for action in ("auto_merge_enabled", "reopened", "synchronize"):
            key, workers, _ = self.run_pr(action, history=[run])
            self.assertEqual(key, group)
            builds.append(workers)
        self.assertEqual(sum(bool(work) for work in builds), 1)
        pending = dict(run, id=11, status="queued", conclusion=None)
        self.assertFalse(self.run_pr("auto_merge_enabled", history=[run, pending])[1])
        self.assertEqual(self.run_pr("synchronize", history=[run], attempt=2)[1], first)

    def assert_gates(self, outputs, attempt, *, failed=None, error=None):
        github = {"event_name": "pull_request", "run_attempt": attempt}
        self.assertIn(
            "            plan: ${{ steps.select.outputs.plan }}", SOURCE.splitlines()
        )
        for gate in ("flake-check", "coverage-result"):
            with self.subTest(gate=gate, attempt=attempt, failed=failed):
                rest = SOURCE.split(f"\n    {gate}:\n", 1)[1]
                block = re.split(r"^    \S", rest, maxsplit=1, flags=re.M)[0]
                self.assertIn("NEEDS: ${{ toJSON(needs) }}", block)
                jobs = re.search(r"needs: \[([^\]]+)\]", block)[1].split(", ")
                needs = {"classify": {"result": "success", "outputs": outputs}}
                status = "skipped" if outputs.get("reused") else "success"
                for job in set(jobs) - {"classify"}:
                    needs[job] = {"result": "failure" if job == failed else status}
                context = {"github": github, "needs": needs}
                command = render(re.search(r"run: (.+)", block)[1], context)
                result = subprocess.run(
                    command.split(),
                    cwd=WORKFLOW.parents[2],
                    env=os.environ
                    | {
                        "NEEDS": json.dumps(needs),
                        "GITHUB_RUN_ATTEMPT": attempt,
                    },
                    capture_output=True,
                    text=True,
                )
                if error:
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn(error, result.stderr)
                else:
                    self.assertEqual(result.returncode, 0, result.stderr)
        return set(needs) - {"classify"}

    def test_both_gates_reject_retained_reuse_after_an_intervening_failure(self):
        # Run 8 reused run 7. A failed retry of 7 supersedes that decision,
        # but retrying just the gates of 8 keeps its original classifier outputs.
        plan = ci.make_plan(full=True)
        outputs = {"plan": json.dumps(plan), "full": "true", "reused": "7"}
        workers = self.assert_gates(outputs, "1")
        self.assert_gates(outputs, "2", error="Re-run all jobs")
        self.assertEqual(
            self.run_pr("synchronize", history=attempt_history(), attempt=3)[1],
            workers,
        )

    def test_both_gates_reject_retained_workers_on_a_full_retry(self):
        # Run 7 failed lifecycle, then run 8 failed grouped. Retrying only the
        # failed jobs of run 7 retains the older grouped success from 7.1.
        first = self.classify_pr("ready_for_review")["needs"]["classify"]["outputs"]
        self.assertFalse(first.get("reused"))
        self.assert_gates(first, "1", failed="lifecycle", error="lifecycle")
        self.assert_gates(first, "1", failed="grouped", error="grouped")
        self.assert_gates(first, "2", error="Re-run all jobs")
        fresh = self.classify_pr("ready_for_review", attempt=2)["needs"]["classify"][
            "outputs"
        ]
        self.assert_gates(fresh, "2")
        missing = {"plan": json.dumps(ci.make_plan(full=True)), "full": "true"}
        self.assert_gates(missing, "2", error="Re-run all jobs")

    def test_latest_matching_attempt_controls_worker_reuse(self):
        _, workers, _ = self.run_pr("ready_for_review")
        for change in (
            {},
            dict(status="queued", conclusion=None, run_started_at=None),
            dict(status="in_progress", conclusion=None),
            dict(display_title=None),
            dict(display_title=None, pull_requests=[{"number": "42"}, None]),
            dict(display_title="", status="in_progress", conclusion=None),
            dict(run_started_at=None),
            dict(run_started_at="2026-12-20T10:00:00Z"),
            dict(run_started_at="invalid"),
        ):
            with self.subTest(change=change):
                history = attempt_history(**change)
                self.assertEqual(
                    self.run_pr("ready_for_review", history=history)[1], workers
                )
        for change in (
            dict(id=10),  # The classifier's own run.
            dict(display_title=None, pull_requests=[{"number": 43}]),
            dict(id=11, display_title=f"Flake Check 43 @ {BASE}"),
            dict(id=11, display_title=f"Flake Check 42 @ {HEAD}"),
            dict(id=11, head_sha=BASE),
            dict(id=11, event="workflow_dispatch"),
            dict(run_attempt=3, run_started_at="2026-12-20T09:00:00Z"),
        ):
            with self.subTest(change=change):
                self.assertFalse(
                    self.run_pr("ready_for_review", history=attempt_history(**change))[
                        1
                    ]
                )
        passed, retry = attempt_history(conclusion="success")
        passed["conclusion"] = "failure"
        success = [dict(name=gate, conclusion="success") for gate in VALIDATION_GATES]
        failed = [dict(name=gate, conclusion="failure") for gate in VALIDATION_GATES]
        for first, second, expected in (
            (failed, success, set()),
            (success, failed, workers),
        ):
            with self.subTest(second=second):
                _, started, _ = self.run_pr(
                    "ready_for_review",
                    history=[retry, passed],
                    attempts={"7/attempts/1": first, "7/attempts/2": second},
                )
                self.assertEqual(started, expected)

    def test_incomplete_history_requires_fresh_workers(self):
        passed, _ = attempt_history()
        _, workers, _ = self.run_pr("ready_for_review")
        duplicate = dict(passed, run_started_at="2026-12-20T08:00:00Z")
        for page, expected in (
            ({"workflow_runs": [passed]}, workers),
            ({"workflow_runs": [passed], "total_count": 2}, workers),
            ({"workflow_runs": [passed, duplicate], "total_count": 2}, workers),
            ({"workflow_runs": [passed], "total_count": 1}, set()),
        ):
            with self.subTest(page=page):
                _, started, _ = self.run_pr("ready_for_review", history_page=page)
                self.assertEqual(started, expected)

    def test_stale_partial_and_superseded_suites_cannot_replace_fresh_work(self):
        group, workers, title = self.run_pr("opened")
        run = dict(
            id=7,
            event="pull_request",
            head_sha=HEAD,
            display_title=title,
            run_attempt=1,
            run_started_at="2026-12-20T10:00:00Z",
            status="completed",
            conclusion="success",
        )
        for change in (
            dict(conclusion="failure"),
            dict(status="in_progress"),
        ):
            with self.subTest(change=change):
                latest = dict(
                    run, id=8, run_started_at="2026-12-20T11:00:00Z", **change
                )
                self.assertEqual(
                    self.run_pr("synchronize", history=[latest, run])[1], workers
                )
        for gate in VALIDATION_GATES:
            jobs = [dict(name=gate, conclusion="success")]
            self.assertEqual(
                self.run_pr("auto_merge_enabled", history=[run], jobs=jobs)[1], workers
            )
        for change in (dict(number=43), dict(head=BASE), dict(source="fork/config")):
            other, started, _ = self.run_pr("synchronize", **change)
            self.assertNotEqual(group, other)
            if "source" in change:
                self.assertFalse(started)

    def test_partial_plans_never_publish_required_names(self):
        names = re.findall(r"^        name: (.+)$", SOURCE, re.M)
        for full in ("false", None):
            context = {
                "needs": {"classify": {"outputs": {"full": full}}},
                "github": {
                    "event_name": "pull_request",
                    "repository": "owner/config",
                    "event": {
                        "pull_request": {
                            "head": {"repo": {"full_name": "owner/config"}}
                        }
                    },
                },
            }
            self.assertEqual(
                {render(name, context) for name in names},
                {"affected-checks", "affected-checks-only"},
            )

    def test_request_jobs_queue_together_for_the_exact_revision(self):
        for workflow, key in (
            ("auto-format.yml", "needs.format.outputs.formatted-sha"),
            ("copilot-auto-merge.yml", "github.event.review.commit_id"),
        ):
            with self.subTest(workflow=workflow):
                source = WORKFLOW.with_name(workflow).read_text()
                rest = source.split("\n  request-full:\n", 1)[1]
                job = re.split(r"^  \S", rest, maxsplit=1, flags=re.M)[0]
                block = job.split("\n    concurrency:\n", 1)[1]
                settings = re.split(r"^    \S", block, maxsplit=1, flags=re.M)[
                    0
                ].splitlines()
                self.assertIn("      group: request-full-${{ " + key + " }}", settings)
                self.assertIn("      queue: max", settings)
                checkout = job.split("sparse-checkout:", 1)[1].split(
                    "sparse-checkout-cone-mode:", 1
                )[0]
                for script in ("request-full-suite.sh", "flake_ci.py"):
                    self.assertIn(f".github/scripts/{script}", checkout)
