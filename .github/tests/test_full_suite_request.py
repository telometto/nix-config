"""Merge automation must request full validation for the revision it will merge."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
REVISION = "a" * 40


class FullSuiteRequestTests(unittest.TestCase):
    def request(
        self,
        *,
        expected="",
        source="owner/config",
        state="open",
        api_failure=False,
        existing="",
        history=None,
        gates=None,
        conclusion="",
        workers=None,
    ):
        with tempfile.TemporaryDirectory() as scratch:
            root = Path(scratch)
            gh = root / "gh"
            gh.write_text(
                "#!"
                + sys.executable
                + "\n"
                + """
import json, os, pathlib, sys
if sys.argv[1] == 'api':
    if os.environ['API_FAILURE'] == '1': sys.exit(1)
    path = sys.argv[2]
    history = json.loads(os.environ['HISTORY'])
    if '/pulls/' in path:
        print(os.environ['PR_JSON'])
    elif '/workflows/' in path:
        print(json.dumps({'workflow_runs': [
            {'id': run_id,
             'status': 'completed' if kind in ('success', 'failed', 'partial-completed') else 'in_progress',
             'conclusion': os.environ['CONCLUSION'] or ('failure' if kind == 'failed' else 'success' if kind in ('success', 'partial-completed') else None)}
            for run_id, kind in history
        ]}))
    elif '/runs/' in path:
        run_id = int(path.split('/runs/')[1].split('/')[0])
        existing = dict(history)[run_id]
        jobs = [{'id': run_id * 10, 'name': 'classify', 'conclusion': 'success'}]
        gates = json.loads(os.environ['GATES'])
        if gates is None:
            gates = {name: 'success' if existing == 'success' else 'failure' for name in ('flake-check', 'full-suite')} if existing in ('success', 'failed') else {}
        jobs.extend({'id': run_id * 10 + offset, 'name': name, 'conclusion': outcome}
                    for offset, (name, outcome) in enumerate(gates.items(), start=1))
        jobs.extend({'id': run_id * 10 + offset, 'name': name, 'conclusion': outcome}
                    for offset, (name, outcome) in enumerate(json.loads(os.environ['WORKERS']).items(), start=5))
        print(json.dumps({'jobs': jobs}))
    elif path.endswith('/logs'):
        run_id = int(path.split('/jobs/')[1].split('/')[0]) // 10
        existing = dict(history)[run_id]
        if existing == 'unavailable': sys.exit(1)
        print('2026-12-09T12:00:00.000Z ' + json.dumps({'full': existing == 'full', 'evaluate': True, 'lifecycle': True}))
    else:
        raise ValueError(path)
else:
    pathlib.Path(os.environ['REQUEST']).write_text(json.dumps(sys.argv[1:]))
"""
            )
            gh.chmod(0o755)
            result = subprocess.run(
                ["bash", str(ROOT / ".github/scripts/request-full-suite.sh"), "42"],
                env=os.environ
                | {
                    "PATH": f"{root}:{os.environ['PATH']}",
                    "GITHUB_REPOSITORY": "owner/config",
                    "GITHUB_OUTPUT": str(root / "outputs"),
                    "EXPECTED_SHA": expected,
                    "API_FAILURE": str(int(api_failure)),
                    "GATES": json.dumps(gates),
                    "CONCLUSION": conclusion,
                    "WORKERS": json.dumps(workers or {}),
                    "HISTORY": json.dumps(
                        history
                        if history is not None
                        else [(7, existing)]
                        if existing
                        else []
                    ),
                    "REQUEST": str(root / "request"),
                    "PR_JSON": json.dumps(
                        {
                            "state": state,
                            "head": {
                                "sha": REVISION,
                                "ref": "codex/full-suite",
                                "repo": {"full_name": source},
                            },
                        }
                    ),
                },
                capture_output=True,
                text=True,
            )
            request = (
                json.loads((root / "request").read_text())
                if (root / "request").exists()
                else None
            )
            outputs = (
                (root / "outputs").read_text() if (root / "outputs").exists() else ""
            )
            return result, request, outputs

    def test_requests_the_current_branch_with_an_immutable_revision_guard(self):
        result, request, outputs = self.request(expected=REVISION)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            request,
            [
                "workflow",
                "run",
                "flake-check.yml",
                "--repo",
                "owner/config",
                "--ref",
                "codex/full-suite",
                "-f",
                f"expected_sha={REVISION}",
            ],
        )
        self.assertEqual(outputs, f"requested-sha={REVISION}\n")

    def test_new_commit_cannot_reuse_an_older_review_request(self):
        result, request, outputs = self.request(expected="b" * 40)
        self.assertNotEqual(result.returncode, 0)
        self.assertIsNone(request)
        self.assertEqual(outputs, "")

    def test_active_full_run_is_reused_without_starting_duplicate_builds(self):
        result, request, outputs = self.request(existing="full")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIsNone(request)
        self.assertEqual(outputs, f"requested-sha={REVISION}\n")

    def test_successful_full_validation_of_the_same_head_is_reused(self):
        result, request, outputs = self.request(existing="success")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIsNone(request)
        self.assertEqual(outputs, f"requested-sha={REVISION}\n")

    def test_failed_full_attempt_cannot_satisfy_a_new_merge_request(self):
        result, request, _ = self.request(existing="failed")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIsNotNone(request)

    def test_superseded_success_or_active_full_run_cannot_suppress_a_retry(self):
        for latest in ("failed", "partial", "partial-completed", "unavailable"):
            for older in ("success", "full"):
                for history in ([(8, latest), (7, older)], [(7, older), (8, latest)]):
                    with self.subTest(history=history):
                        result, request, outputs = self.request(history=history)
                        self.assertEqual(result.returncode, 0, result.stderr)
                        self.assertIsNotNone(request, result.stdout)
                        self.assertEqual(outputs, f"requested-sha={REVISION}\n")

    def test_latest_full_run_is_reused_regardless_of_api_order(self):
        for latest in ("success", "full"):
            for history in ([(8, latest), (7, "failed")], [(7, "failed"), (8, latest)]):
                with self.subTest(history=history):
                    result, request, outputs = self.request(history=history)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertIsNone(request)
                    self.assertIn("(run 8)", result.stdout)
                    self.assertEqual(outputs, f"requested-sha={REVISION}\n")

    def test_completed_reuse_requires_both_mandatory_gates(self):
        for outcome in ("failure", "cancelled", "skipped", None, "missing"):
            for gate in ("flake-check", "full-suite"):
                gates = {"flake-check": "success", "full-suite": "success"}
                if outcome == "missing":
                    del gates[gate]
                else:
                    gates[gate] = outcome
                with self.subTest(gate=gate, outcome=outcome):
                    result, request, outputs = self.request(
                        existing="success", gates=gates
                    )
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertIsNotNone(request, result.stdout)
                    self.assertEqual(outputs, f"requested-sha={REVISION}\n")

    def test_failed_run_conclusion_cannot_reuse_successful_gate_jobs(self):
        for conclusion in ("failure", "cancelled"):
            with self.subTest(conclusion=conclusion):
                result, request, _ = self.request(
                    existing="success", conclusion=conclusion
                )
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIsNotNone(request, result.stdout)

    def test_active_reuse_waits_for_pending_gates_but_retries_terminal_failures(self):
        for outcome in (None, "failure", "cancelled", "skipped"):
            with self.subTest(outcome=outcome):
                result, request, _ = self.request(
                    existing="full",
                    gates={"full-suite": "success", "flake-check": outcome},
                )
                self.assertEqual(result.returncode, 0, result.stderr)
                if outcome is None:
                    self.assertIsNone(request)
                else:
                    self.assertIsNotNone(request, result.stdout)

    def test_active_reuse_rejects_failed_selected_workers_before_gates_start(self):
        for failed in ("grouped", "lifecycle"):
            for outcome in ("failure", "cancelled", "skipped", "timed_out"):
                workers = {"grouped": None, "lifecycle": None, failed: outcome}
                with self.subTest(workers=workers):
                    result, request, outputs = self.request(
                        existing="full", workers=workers
                    )
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertIsNotNone(request, result.stdout)
                    self.assertEqual(outputs, f"requested-sha={REVISION}\n")

    def test_active_reuse_allows_successful_and_pending_selected_workers(self):
        for outcome in (None, "success"):
            with self.subTest(outcome=outcome):
                result, request, outputs = self.request(
                    existing="full", workers={"grouped": outcome, "lifecycle": None}
                )
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIsNone(request)
                self.assertEqual(outputs, f"requested-sha={REVISION}\n")

    def test_partial_or_unverifiable_run_does_not_count_as_full_validation(self):
        for existing in ("partial", "unavailable"):
            with self.subTest(existing=existing):
                result, request, _ = self.request(existing=existing)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIsNotNone(request)

    def test_fork_closed_pr_and_api_failure_do_not_dispatch_or_authorize_merge(self):
        for kwargs in (
            {"source": "fork/config"},
            {"state": "closed"},
            {"api_failure": True},
        ):
            with self.subTest(kwargs=kwargs):
                result, request, outputs = self.request(**kwargs)
                self.assertNotEqual(result.returncode, 0)
                self.assertIsNone(request)
                self.assertEqual(outputs, "")
