"""The real evaluator must discover deploy profiles and propagate failures."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class DeploymentEvaluation(unittest.TestCase):
    def run_evaluator(self, *, fail=False):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            fake = root / "nix"
            fake.write_text(
                "#!"
                + sys.executable
                + "\n"
                + """
import json, os, sys
args = sys.argv[1:]
assert args[0] == "eval", args
with open(os.environ["CALLS"], "a") as stream:
    stream.write(json.dumps(args) + "\\n")
target = args[args.index("--raw") + 1]
if os.environ.get("FAIL_DEPLOY") == "1" and target.endswith("profiles.system.path.drvPath"):
    print("synthetic deployment evaluation failure", file=sys.stderr)
    sys.exit(7)
if "--apply" in args:
    if target.endswith("#nixosConfigurations"): print("fixture-host")
    elif target.endswith("#deploy.nodes"): print("fixture")
    elif target.endswith(".profiles"): print("system")
    elif "#checks." in target: print("deploy-schema")
    elif "#devShells." in target: print("default")
    else: raise ValueError(target)
else:
    print("/nix/store/" + "0" * 32 + "-synthetic.drv")
"""
            )
            fake.chmod(0o755)
            env = os.environ | {
                "PATH": f"{root}:{os.environ['PATH']}",
                "CALLS": str(root / "calls"),
                "FAIL_DEPLOY": str(int(fail)),
                "GITHUB_STEP_SUMMARY": str(root / "summary"),
                "TMPDIR": str(root),
            }
            result = subprocess.run(
                [
                    "bash",
                    str(ROOT / ".github/scripts/evaluate-flake-outputs.sh"),
                    "path:synthetic",
                ],
                env=env,
                capture_output=True,
                text=True,
            )
            calls = [
                json.loads(line) for line in (root / "calls").read_text().splitlines()
            ]
            return result, calls

    def test_profiles_are_discovered_and_evaluated_without_activation(self):
        result, calls = self.run_evaluator()
        self.assertEqual(result.returncode, 0, result.stderr)
        targets = [call[call.index("--raw") + 1] for call in calls]
        self.assertIn("path:synthetic#deploy.nodes.fixture.profiles", targets)
        self.assertIn(
            "path:synthetic#deploy.nodes.fixture.profiles.system.path.drvPath", targets
        )
        self.assertTrue(all(call[0] == "eval" for call in calls))

    def test_deployment_derivation_failure_fails_the_gate(self):
        result, calls = self.run_evaluator(fail=True)
        self.assertEqual(result.returncode, 7)
        self.assertIn("deployment evaluation failure", result.stderr)
        self.assertTrue(
            any("profiles.system.path.drvPath" in " ".join(call) for call in calls)
        )
