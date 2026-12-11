"""Exercise revision rejection, recovery dispatch, and latest-suite eligibility."""

import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import textwrap
import unittest

from test_flake_ci import ci
from test_flake_concurrency import expression_value, WORKFLOW

ROOT = WORKFLOW.parents[2]


class StaleFullRequestTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        source = WORKFLOW.read_text()
        block = source.split("\n    repair-stale:\n", 1)[1].split(
            "\n    grouped:\n", 1
        )[0]
        cls.condition = re.search(r"^        if: (.+)$", block, re.MULTILINE)[1]
        cls.script = textwrap.dedent(block.split("              run: |\n", 1)[1])
        assert "stale: ${{ steps.select.outputs.stale }}" in source

    def classify(self, expected, resolved):
        with tempfile.TemporaryDirectory() as scratch:
            root = Path(scratch)
            event = root / "event.json"
            event.write_text("{}")
            outputs = root / "outputs"
            result = subprocess.run(
                [
                    sys.executable,
                    "-B",
                    str(ROOT / ".github/scripts/flake_ci.py"),
                    "classify",
                    "--full",
                ],
                env=os.environ
                | {
                    "EXPECTED_SHA": expected,
                    "GITHUB_SHA": resolved,
                    "GITHUB_EVENT_NAME": "workflow_dispatch",
                    "GITHUB_EVENT_PATH": str(event),
                    "GITHUB_OUTPUT": str(outputs),
                    "GITHUB_STEP_SUMMARY": "",
                },
                capture_output=True,
                text=True,
            )
            output = (
                dict(line.split("=", 1) for line in outputs.read_text().splitlines())
                if outputs.exists()
                else {}
            )
            return result, output

    def repair(self, resolved, *, exit_code=0):
        with tempfile.TemporaryDirectory() as scratch:
            root = Path(scratch)
            gh = root / "gh"
            gh.write_text(
                "#!" + sys.executable + "\n"
                "import json, os, pathlib, sys\n"
                "pathlib.Path(os.environ['RECOVERY_ARGS']).write_text(json.dumps(sys.argv[1:]))\n"
                "sys.exit(int(os.environ['RECOVERY_EXIT']))\n"
            )
            gh.chmod(0o755)
            args_file = root / "args.json"
            result = subprocess.run(
                ["bash", "-e", "-o", "pipefail", "-c", self.script],
                env=os.environ
                | {
                    "PATH": str(root) + os.pathsep + os.environ["PATH"],
                    "GITHUB_REPOSITORY": "owner/config",
                    "GITHUB_REF_NAME": "codex/full-suite",
                    "GITHUB_SHA": resolved,
                    "RECOVERY_ARGS": str(args_file),
                    "RECOVERY_EXIT": str(exit_code),
                },
                capture_output=True,
                text=True,
            )
            return result, json.loads(args_file.read_text())

    def recovery_selected(self, *, stale, event="workflow_dispatch", affected=False):
        return expression_value(
            self.condition,
            {
                "github": {"event_name": event},
                "inputs": {"affected": affected},
                "needs": {"classify": {"outputs": {"stale": stale}}},
            },
        )

    def test_rejected_stale_suite_gets_a_new_valid_current_head_suite(self):
        current = "b" * 40
        rejected, output = self.classify("a" * 40, current)
        self.assertNotEqual(rejected.returncode, 0)
        self.assertEqual(rejected.stdout, "")
        self.assertEqual(output, {"stale": "true"})
        self.assertTrue(self.recovery_selected(stale=output["stale"]))

        repair, args = self.repair(current)
        self.assertEqual(repair.returncode, 0, repair.stderr)
        self.assertEqual(
            args,
            [
                "workflow",
                "run",
                "flake-check.yml",
                "--repo",
                "owner/config",
                "--ref",
                "codex/full-suite",
                "-f",
                f"expected_sha={current}",
            ],
        )
        valid, outputs = self.classify(current, current)
        self.assertEqual(valid.returncode, 0, valid.stderr)
        plan = json.loads(outputs["plan"])
        needs = {
            "classify": {"result": "success", "outputs": outputs},
            "grouped": {"result": "success"},
            "lifecycle": {"result": "success"},
        }
        self.assertTrue(plan["full"])
        self.assertEqual(ci.gate_errors(needs, require_full=True), [])
        # The repair creates a newer eligible suite, rather than relying on an
        # older success hidden by the rejected request's failed suite.
        suites = {100: 0, 101: rejected.returncode}
        self.assertNotEqual(suites[max(suites)], 0)
        if repair.returncode == 0:
            suites[102] = valid.returncode
        self.assertEqual(suites[max(suites)], 0)

    def test_recovery_keeps_revision_guards_when_the_branch_advances_again(self):
        expected = "a" * 40
        for resolved in ("b" * 40, "c" * 40):
            rejected, output = self.classify(expected, resolved)
            self.assertNotEqual(rejected.returncode, 0)
            self.assertEqual(output, {"stale": "true"})
            repair, args = self.repair(resolved)
            self.assertEqual(repair.returncode, 0, repair.stderr)
            self.assertEqual(args[-1], f"expected_sha={resolved}")
            expected = resolved
        valid, output = self.classify(expected, expected)
        self.assertEqual(valid.returncode, 0, valid.stderr)
        self.assertEqual(output["full"], "true")
        self.assertNotIn("stale", output)

    def test_recovery_only_runs_for_rejected_direct_dispatches(self):
        self.assertFalse(self.recovery_selected(stale=""))
        self.assertFalse(self.recovery_selected(stale="true", event="pull_request"))
        self.assertFalse(self.recovery_selected(stale="true", affected=True))
        rejected, output = self.classify("invalid", "b" * 40)
        self.assertNotEqual(rejected.returncode, 0)
        self.assertEqual(output, {})

    def test_recovery_api_failure_is_not_reported_as_success(self):
        result, _ = self.repair("b" * 40, exit_code=37)
        self.assertEqual(result.returncode, 37)

    def test_reusable_caller_allows_repair_permission_but_workers_stay_readonly(self):
        caller = WORKFLOW.with_name("affected-checks.yml").read_text()
        call = caller.split("\n    affected:\n", 1)[1].split(
            "\n    request-full:\n", 1
        )[0]
        self.assertIn(
            "        permissions:\n            contents: read\n            actions: write",
            call,
        )
        source = WORKFLOW.read_text()
        self.assertIn("\npermissions:\n    contents: read\n", source)
        for job in ("classify", "grouped", "lifecycle"):
            block = re.search(
                r"^    " + job + r":\n([\s\S]*?)(?=^    [a-z-]+:|\Z)",
                source,
                re.MULTILINE,
            )[1]
            self.assertNotIn("        permissions:", block)
        self.assertFalse(self.recovery_selected(stale="true", affected=True))
