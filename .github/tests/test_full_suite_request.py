"""Merge automation must request full validation for the revision it will merge."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

from test_flake_ci import VALIDATION_GATES, attempt_history

ROOT = Path(__file__).resolve().parents[2]
REVISION = "a" * 40
BASE = "b" * 40
REQUEST_OUTPUTS = (
    f"requested-sha={REVISION}\nrequested-base={BASE}\nrequested-base-ref=main\n"
)
# The helper installed by the first PR must also handle the five-worker rollout.
WORKERS = ("evaluate", "deployment", "runtime", "grouped", "lifecycle")


def fixture_shell(*commands):
    checks = "".join(
        f'[[ $(command -v {name}) == "$FIXTURE_BIN/{name}" ]] || exit 70\n'
        for name in commands
    )
    return 'export PATH="$FIXTURE_BIN:$PATH"\n' + checks


class FullSuiteRequestFixture:
    def request(
        self,
        *,
        expected=REVISION,
        expected_base=BASE,
        expected_base_ref="main",
        source="owner/config",
        state="open",
        changed_pr=None,
        change_after="jobs",
        api_failure=False,
        existing="partial-completed",
        history=None,
        runs=None,
        after_jobs=None,
        attempts=None,
        gates=None,
        conclusion="",
        workers=None,
        plan=None,
    ):
        with tempfile.TemporaryDirectory() as scratch:
            root = Path(scratch)
            sleep = root / "sleep"
            sleep.write_text(
                """#!/bin/sh
case "$HISTORY$AFTER_JOBS" in *stuck*|*queued*) exit 75 ;; esac
# Only advance the run when polling, never during a confirmation read.
if [ -s "$FIXTURE_BIN/pending" ]; then
    touch "$FIXTURE_BIN/finished"
fi
"""
            )
            sleep.chmod(0o755)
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
    marker = pathlib.Path(os.environ['REQUEST']).with_name('pending')
    if marker.exists() and dict(history).get(7) == 'superseded':
        history.append((8, 'failed'))
    if '/pulls/' in path:
        pr = json.loads(os.environ['PR_JSON'])
        if marker.with_name(os.environ['CHANGE_AFTER']).exists():
            pr.update(json.loads(os.environ['CHANGED_PR']))
        print(json.dumps(pr))
    elif '/workflows/' in path:
        if 'event=pull_request' not in path: sys.exit(65)
        if marker.exists() and os.environ['CHANGE_AFTER'] == 'pending':
            sys.exit('polled a stale revision')
        if marker.with_name('finished').exists():
            history = [(run_id, 'failed') for run_id, _ in history]
        runs = json.loads(os.environ['RUNS'])
        if marker.with_name('jobs').exists() and os.environ['AFTER_JOBS']:
            runs = json.loads(os.environ['AFTER_JOBS'])
        if not {'--paginate', '--slurp'} <= set(sys.argv): sys.exit(64)
        runs = runs or [
            {'id': run_id, 'run_attempt': 1, 'event': 'pull_request', 'head_sha': 'a'*40,
             'run_started_at': f'2026-12-20T{run_id:02}:00:00Z',
             'display_title': 'Flake Check 42 @ ' + 'b'*40,
             'status': 'completed' if kind in ('success', 'failed', 'partial-completed') else 'in_progress',
             'conclusion': os.environ['CONCLUSION'] or ('failure' if kind == 'failed' else 'success' if kind in ('success', 'partial-completed') else None)}
            for run_id, kind in history
        ]
        print(json.dumps([{'workflow_runs': runs[i:i+100], 'total_count': len(runs)}
                          for i in range(0, len(runs) or 1, 100)]))
    elif '/runs/' in path:
        marker.with_name('jobs').touch()
        run_id = int(path.split('/runs/')[1].split('/')[0])
        attempt = int(path.split('/attempts/')[1].split('/')[0])
        attempts = json.loads(os.environ['ATTEMPTS'])
        existing = attempts[f'{run_id}/{attempt}'] if attempts else dict(history)[run_id]
        pending = existing == 'stuck' or (existing in ('starting', 'superseded') and not marker.exists())
        if pending: marker.touch()
        elif existing not in ('success','failed','partial-completed'): marker.write_text('finish')
        jobs = [{'id': run_id * 10, 'name': 'classify', 'conclusion': None if pending else 'success'}]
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
        plan = json.loads(os.environ['PLAN'])
        plan['full'] = existing in ('full', 'starting', 'superseded')
        print('2026-12-09T12:00:00.000Z ' + json.dumps(plan))
    else:
        raise ValueError(path)
else:
    pathlib.Path(os.environ['REQUEST']).write_text(json.dumps(sys.argv[1:]))
"""
            )
            gh.chmod(0o755)
            result = subprocess.run(
                [
                    "bash",
                    "-ec",
                    fixture_shell("gh", "sleep") + 'source "$1" 42',
                    "fixture",
                    str(ROOT / ".github/scripts/request-full-suite.sh"),
                ],
                env=os.environ
                | {
                    "FIXTURE_BIN": str(root),
                    "GITHUB_REPOSITORY": "owner/config",
                    "GITHUB_OUTPUT": str(root / "outputs"),
                    "EXPECTED_SHA": expected,
                    "EXPECTED_BASE": expected_base,
                    "EXPECTED_BASE_REF": expected_base_ref,
                    "CHANGED_PR": json.dumps(changed_pr or {}),
                    "CHANGE_AFTER": change_after,
                    "API_FAILURE": str(int(api_failure)),
                    "GATES": json.dumps(gates),
                    "CONCLUSION": conclusion,
                    "WORKERS": json.dumps(workers or {}),
                    "PLAN": json.dumps(
                        plan if plan is not None else dict.fromkeys(WORKERS, True)
                    ),
                    "RUNS": json.dumps(runs),
                    "AFTER_JOBS": json.dumps(after_jobs) if after_jobs else "",
                    "ATTEMPTS": json.dumps(attempts),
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
                            "base": {"sha": BASE, "ref": "main"},
                            "head": {
                                "sha": REVISION,
                                "ref": "codex/full-suite",
                                "repo": {"full_name": source},
                            },
                        }
                    ),
                },
                timeout=10,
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


class FullSuiteRequestTests(FullSuiteRequestFixture, unittest.TestCase):
    def test_promote_only_a_native_pr_run_for_the_pinned_revision(self):
        result, request, outputs = self.request(expected=REVISION)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(request, ["run", "rerun", "7", "--repo", "owner/config"])
        self.assertEqual(outputs, REQUEST_OUTPUTS)

    def test_original_target_is_required_before_requesting_validation(self):
        for change in (
            {"expected": ""},
            {"expected_base": ""},
            {"expected_base_ref": ""},
            {"expected_base": "c" * 40},
            {"expected_base_ref": "other"},
        ):
            with self.subTest(change=change):
                result, request, outputs = self.request(**change)
                self.assertNotEqual(result.returncode, 0)
                self.assertIsNone(request)
                self.assertEqual(outputs, "")

    def test_missing_pr_run_cannot_fall_back_to_dispatch(self):
        result, request, outputs = self.request(history=[])
        self.assertNotEqual(result.returncode, 0)
        self.assertIsNone(request)
        self.assertEqual(outputs, "")

    def test_new_commit_cannot_reuse_an_older_review_request(self):
        result, request, outputs = self.request(expected="b" * 40)
        self.assertNotEqual(result.returncode, 0)
        self.assertIsNone(request)
        self.assertEqual(outputs, "")

    def test_pr_changes_while_waiting_stop_the_next_poll(self):
        for change in (
            {"state": "closed"},
            {"base": {"sha": "c" * 40, "ref": "main"}},
            {"base": {"sha": BASE, "ref": "other"}},
            {"head": {"sha": "c" * 40, "repo": {"full_name": "owner/config"}}},
            {"head": {"sha": REVISION, "repo": {"full_name": "fork/config"}}},
        ):
            with self.subTest(change=change):
                result, request, outputs = self.request(
                    existing="superseded", changed_pr=change, change_after="pending"
                )
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn("polled a stale revision", result.stderr)
                self.assertIsNone(request)
                self.assertEqual(outputs, "")

    def test_recheck_before_rerun_reuse_and_output(self):
        for existing, change_after in (
            ("failed", "jobs"),
            ("success", "jobs"),
            ("full", "jobs"),
            ("failed", "request"),
        ):
            with self.subTest(existing=existing, change_after=change_after):
                result, request, outputs = self.request(
                    existing=existing,
                    changed_pr={"base": {"sha": "c" * 40}},
                    change_after=change_after,
                )
                self.assertNotEqual(result.returncode, 0)
                if change_after == "request":
                    self.assertIsNotNone(request)
                else:
                    self.assertIsNone(request)
                self.assertEqual(outputs, "")

    def test_active_full_run_is_reused_without_starting_duplicate_builds(self):
        result, request, outputs = self.request(existing="full")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIsNone(request)
        self.assertEqual(outputs, REQUEST_OUTPUTS)

    def test_second_request_waits_for_classification_before_retrying(self):
        result, request, outputs = self.request(existing="starting")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIsNone(request)
        self.assertEqual(outputs, REQUEST_OUTPUTS)

    def test_newer_failure_during_classification_prevents_reuse(self):
        result, request, _ = self.request(existing="superseded")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIsNotNone(request)

    def test_pending_classification_never_starts_a_second_suite(self):
        result, request, outputs = self.request(history=[(8, "stuck"), (7, "success")])
        self.assertNotEqual(result.returncode, 0)
        self.assertIsNone(request)
        self.assertEqual(outputs, "")

    def test_successful_full_validation_of_the_same_head_is_reused(self):
        result, request, outputs = self.request(existing="success")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIsNone(request)
        self.assertEqual(outputs, REQUEST_OUTPUTS)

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
                        self.assertEqual(outputs, REQUEST_OUTPUTS)

    def test_latest_full_run_is_reused_regardless_of_api_order(self):
        for latest in ("success", "full"):
            for history in ([(8, latest), (7, "failed")], [(7, "failed"), (8, latest)]):
                with self.subTest(history=history):
                    result, request, outputs = self.request(history=history)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertIsNone(request)
                    self.assertIn("(run 8)", result.stdout)
                    self.assertEqual(outputs, REQUEST_OUTPUTS)

    def test_request_finds_a_newer_retry_on_the_second_page(self):
        passed, retry = attempt_history()
        other = [
            dict(passed, id=i, display_title=f"Flake Check 43 @ {BASE}")
            for i in range(9, 108)
        ]
        result, request, _ = self.request(
            runs=other + [passed, retry], attempts={"7/2": "failed", "8/1": "success"}
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(request, ["run", "rerun", "7", "--repo", "owner/config"])

    def test_request_follows_latest_matching_attempt(self):
        result, request, _ = self.request(
            runs=attempt_history(),
            attempts={"7/1": "success", "7/2": "failed"},
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(request, ["run", "rerun", "7", "--repo", "owner/config"])
        passed, retry = attempt_history(conclusion="success")
        passed["conclusion"] = "failure"
        result, request, _ = self.request(
            runs=[retry, passed], attempts={"7/1": "failed", "7/2": "success"}
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIsNone(request)
        self.assertIn("(run 7)", result.stdout)
        for title in ("Flake Check 43 @ " + "b" * 40, "Flake Check 42 @ " + "c" * 40):
            runs = attempt_history(id=9, display_title=title)
            result, request, _ = self.request(
                history=[(9, "failed"), (8, "success")], runs=runs
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIsNone(request)
            self.assertIn("(run 8)", result.stdout)

    def test_queued_retry_during_jobs_read_invalidates_success(self):
        _, queued = attempt_history(status="queued", conclusion=None)
        first = dict(queued, run_attempt=1, status="completed", conclusion="success")
        result, request, outputs = self.request(
            existing="success", runs=[first], after_jobs=[queued]
        )
        self.assertEqual(result.returncode, 75, result.stderr)
        self.assertIsNone(request)
        self.assertEqual(outputs, "")

    def test_new_full_run_during_jobs_read_prevents_duplicate_rerun(self):
        newer, _ = attempt_history()
        for old in ("partial-completed", "full"):
            with self.subTest(old=old):
                first = dict(newer, id=7, run_started_at="2026-12-20T09:00:00Z")
                if old == "full":
                    first.update(status="in_progress", conclusion=None)
                result, request, _ = self.request(
                    history=[(7, old), (8, "success")],
                    runs=[first],
                    after_jobs=[newer, first],
                )
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIsNone(request)
                self.assertIn("(run 8)", result.stdout)

    def test_request_waits_for_pending_or_uncertain_retry(self):
        for change in (
            dict(status="queued", conclusion=None, run_started_at=None),
            dict(status="in_progress", conclusion=None),
            dict(display_title=None),
            dict(display_title="", status="in_progress", conclusion=None),
            dict(run_started_at=None),
            dict(run_started_at="2026-12-20T10:00:00Z"),
        ):
            with self.subTest(change=change):
                result, request, outputs = self.request(
                    history=[(7, "stuck"), (8, "success")],
                    runs=attempt_history(**change),
                )
                self.assertEqual(result.returncode, 75, result.stderr)
                self.assertIsNone(request)
                self.assertEqual(outputs, "")

    def test_gate_substrings_are_not_required_checks(self):
        result, request, _ = self.request(
            existing="success",
            gates={"old-flake-check": "success", "full-suite-summary": "success"},
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIsNotNone(request, result.stdout)

    def test_completed_reuse_requires_both_mandatory_gates(self):
        for outcome in ("failure", "cancelled", "skipped", None, "missing"):
            for gate in VALIDATION_GATES:
                gates = dict.fromkeys(VALIDATION_GATES, "success")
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
                    self.assertEqual(outputs, REQUEST_OUTPUTS)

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
        for failed in WORKERS:
            for outcome in ("failure", "cancelled", "skipped", "timed_out"):
                workers = dict.fromkeys(WORKERS)
                workers[failed] = outcome
                with self.subTest(workers=workers):
                    result, request, outputs = self.request(
                        existing="full", workers=workers
                    )
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertIsNotNone(request, result.stdout)
                    self.assertEqual(outputs, REQUEST_OUTPUTS)

    def test_active_reuse_allows_successful_and_pending_selected_workers(self):
        for outcome in (None, "success"):
            with self.subTest(outcome=outcome):
                result, request, outputs = self.request(
                    existing="full",
                    workers=dict.fromkeys(WORKERS, outcome) | {"lifecycle": None},
                )
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIsNone(request)
                self.assertEqual(outputs, REQUEST_OUTPUTS)

    def test_unknown_skipped_job_prevents_active_reuse(self):
        for job in ("repair-stale", "unknown"):
            with self.subTest(job=job):
                result, request, _ = self.request(
                    existing="full", workers={job: "skipped"}
                )
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIsNotNone(request)

    def test_active_full_plan_must_select_every_worker(self):
        for worker in WORKERS:
            with self.subTest(worker=worker):
                plan = dict.fromkeys(WORKERS, True)
                plan[worker] = False
                result, request, _ = self.request(existing="full", plan=plan)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIsNotNone(request, result.stdout)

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
