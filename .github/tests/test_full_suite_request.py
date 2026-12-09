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
    existing = os.environ['EXISTING']
    if '/pulls/' in path:
        print(os.environ['PR_JSON'])
    elif '/workflows/' in path:
        status = 'completed' if existing in ('success', 'failed') else 'in_progress'
        print(json.dumps({'workflow_runs': [{'id': 7, 'status': status}] if existing else []}))
    elif '/runs/' in path:
        jobs = [{'id': 8, 'name': 'classify', 'conclusion': 'success'}]
        if existing in ('success', 'failed'):
            jobs.append({'id': 9, 'name': 'full-suite', 'conclusion': 'success' if existing == 'success' else 'failure'})
        print(json.dumps({'jobs': jobs}))
    elif path.endswith('/logs'):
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
                    "EXISTING": existing,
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
