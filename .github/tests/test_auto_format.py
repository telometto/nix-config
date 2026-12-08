"""Execute the Auto Format shell step with isolated formatter and Git fixtures."""

import os
import subprocess
import tempfile
import textwrap
import unittest
from pathlib import Path

WORKFLOW = Path(__file__).resolve().parents[1] / "workflows/auto-format.yml"


class AutoFormatTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        workflow = WORKFLOW.read_text()
        step = workflow.split("      - name: Check and format files\n", 1)[1]
        step = step.split("\n      - name:", 1)[0]
        cls.script = textwrap.dedent(step.split("        run: |\n", 1)[1])

    def run_step(self, formatter_status):
        with tempfile.TemporaryDirectory(prefix="auto-format-test-") as directory:
            root = Path(directory)
            output = root / "output"
            git_calls = root / "git-calls"
            for name, body in {
                "nix": f"exit {formatter_status}\n",
                "git": 'printf "%s\\n" "$*" >> "$TEST_GIT_CALLS"\n',
            }.items():
                command = root / name
                command.write_text("#!/bin/sh\n" + body)
                command.chmod(0o755)
            result = subprocess.run(
                ["bash", "-e", "-o", "pipefail", "-c", self.script],
                cwd=root,
                env={
                    **os.environ,
                    "PATH": str(root) + os.pathsep + os.environ["PATH"],
                    "GITHUB_OUTPUT": str(output),
                    "TEST_GIT_CALLS": str(git_calls),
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

    def test_success_without_changes_needs_no_commit(self):
        result, output, git_calls = self.run_step(0)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(output, "formatted=false\n")
        self.assertEqual(git_calls, "status --porcelain\n")


if __name__ == "__main__":
    unittest.main()
