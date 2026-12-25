"""Execute the Auto Format shell step with isolated formatter and Git fixtures."""

import json
import os
import re
import subprocess
import tempfile
import textwrap
import unittest
from pathlib import Path

from test_full_suite_request import (
    BASE,
    REVISION,
    FullSuiteRequestFixture,
    fixture_shell,
)

WORKFLOW = Path(__file__).resolve().parents[1] / "workflows/auto-format.yml"
OLD = "b" * 40
GIT = r"""
printf "%s\n" "$*" >> "$TEST_GIT_CALLS"
case "$1" in
    status) if [ "$CHANGED" = 1 ]; then echo ' M file.nix'; fi ;;
    diff) echo file.nix ;;
    commit) echo "$NEW" > head ;;
    push) exit "$PUSH_STATUS" ;;
    rev-parse) cat head ;;
esac
"""


def formatter_actions(sha, *, reviewed=False, clean=False, branch="feature"):
    job = WORKFLOW.read_text().split("\n  auto-merge:\n")[1]
    command = textwrap.dedent(
        job.split("        run: |\n", 1)[1].split("        env:", 1)[0]
    )
    review = {
        "id": 7,
        "user": {"type": "Bot", "login": "copilot-pull-request-reviewer[bot]"},
        "commit_id": sha,
        "state": "COMMENTED",
        "submitted_at": "2026-01-01T00:00:00Z",
    }
    pages = [
        [dict(review, id=6)] if reviewed else [],
        ([review] if reviewed else [])
        + [
            dict(review, id=8, user={"type": "User", "login": "other"}),
            dict(review, id=9, commit_id="c" * 40),
            dict(review, id=10, submitted_at=None),
        ],
    ]
    fixture = r"""
gh() {
    case "$*" in
        "api repos/owner/config/pulls/42") echo "$PR_JSON" ;;
        "api --paginate --slurp repos/owner/config/pulls/42/reviews?per_page=100") echo "$REVIEWS" ;;
        "api --paginate --slurp repos/owner/config/pulls/42/reviews/7/comments?per_page=100") echo "$COMMENTS" ;;
        "pr merge "*) echo "gh $*" ;;
        *) exit 65 ;;
    esac
}
"""
    result = subprocess.run(
        ["bash", "-eu", "-o", "pipefail", "-c", fixture + command],
        env={
            "PATH": os.environ["PATH"],
            "PR_NUMBER": "42",
            "GITHUB_REPOSITORY": "owner/config",
            "VALIDATED_SHA": sha,
            "VALIDATED_BASE": BASE,
            "VALIDATED_BASE_REF": "main",
            "PR_JSON": json.dumps(
                dict(
                    state="open",
                    draft=False,
                    base=dict(ref="main", sha=BASE),
                    head=dict(ref=branch, sha=sha, repo=dict(full_name="owner/config")),
                )
            ),
            "HEAD_REF": branch,
            "REVIEWS": json.dumps(pages),
            "COMMENTS": json.dumps([[], [] if clean else [{"id": 1}]]),
        },
        check=True,
        capture_output=True,
        text=True,
    )
    return [line for line in result.stdout.splitlines() if line.startswith("gh ")]


class AutoFormatTests(FullSuiteRequestFixture, unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        workflow = WORKFLOW.read_text()
        step = workflow.split("      - name: Check and format files\n", 1)[1]
        step = step.split("\n      - name:", 1)[0]
        cls.script = textwrap.dedent(step.split("        run: |\n", 1)[1])

    def run_step(self, formatter_status, *, changed=False, push_status=0):
        with tempfile.TemporaryDirectory(prefix="auto-format-test-") as directory:
            root = Path(directory)
            output = root / "output"
            git_calls = root / "git-calls"
            (root / "head").write_text(OLD)
            for name, body in {
                "nix": f"exit {formatter_status}\n",
                "git": GIT,
            }.items():
                command = root / name
                command.write_text("#!/bin/sh\n" + body)
                command.chmod(0o755)
            result = subprocess.run(
                [
                    "bash",
                    "-e",
                    "-o",
                    "pipefail",
                    "-c",
                    fixture_shell("nix", "git") + self.script,
                ],
                cwd=root,
                env={
                    **os.environ,
                    "FIXTURE_BIN": str(root),
                    "GITHUB_OUTPUT": str(output),
                    "TEST_GIT_CALLS": str(git_calls),
                    "CHANGED": str(int(changed)),
                    "PUSH_STATUS": str(push_status),
                    "NEW": REVISION,
                    "EVENT_NAME": "pull_request",
                    "PR_HEAD_REF": "fixture",
                },
                text=True,
                capture_output=True,
                check=False,
            )
            return (
                result,
                output.read_text() if output.exists() else "",
                git_calls.read_text() if git_calls.exists() else "",
            )

    def test_formatter_failure_fails_before_git_or_success_outputs(self):
        result, output, git_calls = self.run_step(37)
        self.assertEqual(result.returncode, 37, result.stdout + result.stderr)
        self.assertEqual(output, "")
        self.assertEqual(git_calls, "")

    def test_failed_push_publishes_no_revision(self):
        result, output, calls = self.run_step(0, changed=True, push_status=37)
        self.assertIn("push origin HEAD:fixture", calls)
        self.assertEqual(result.returncode, 37, result.stderr)
        self.assertEqual(output, "")

    def test_validation_and_merge_follow_the_pushed_revision(self):
        result, output, calls = self.run_step(0, changed=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("push origin HEAD:fixture", calls)
        pushed = re.search(r"^formatted-sha=(.+)$", output, re.M)[1]
        self.assertEqual(pushed, REVISION)

        formatter, rest = WORKFLOW.read_text().split("\n  request-full:\n")
        request, merge = rest.split("\n  auto-merge:\n")
        self.assertIn("id: check-formatting", formatter)
        self.assertIn("id: full-suite", request)
        values = {
            "github.event.pull_request.head.sha": OLD,
            "steps.check-formatting.outputs.formatted-sha": pushed,
        }

        def resolve(job, field):
            expression = re.search(rf"^ +{field}: \$\{{\{{ (.+) \}}\}}$", job, re.M)[1]
            return values[expression]

        values["needs.format.outputs.formatted-sha"] = resolve(
            formatter, "formatted-sha"
        )
        expected = resolve(request, "EXPECTED_SHA")
        self.assertEqual(expected, pushed)
        self.assertIn(
            'run: bash .github/scripts/request-full-suite.sh "$PR_NUMBER"', request
        )
        result, dispatch, outputs = self.request(expected=expected)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(dispatch, ["run", "rerun", "7", "--repo", "owner/config"])
        self.assertIn("ref: refs/heads/main", request)
        values["steps.full-suite.outputs.requested-sha"] = dict(
            line.split("=", 1) for line in outputs.splitlines()
        )["requested-sha"]
        values["needs.request-full.outputs.requested-sha"] = resolve(
            request, "requested-sha"
        )

        args = formatter_actions(resolve(merge, "VALIDATED_SHA"))[0].split()
        self.assertEqual(args[args.index("--match-head-commit") + 1], pushed)

    def test_success_without_changes_needs_no_commit(self):
        result, output, git_calls = self.run_step(0)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(output, "formatted=false\n")
        self.assertEqual(git_calls, "status --porcelain\n")


if __name__ == "__main__":
    unittest.main()
