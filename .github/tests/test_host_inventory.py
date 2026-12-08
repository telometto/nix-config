"""Public host discovery must not depend on Nix formatting or private inputs."""

import json
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
DISCOVER = ROOT / ".github/scripts/discover_hosts.py"


def discover(*arguments, cwd=None, script=DISCOVER):
    return subprocess.run(
        [sys.executable, "-B", str(script), *map(str, arguments)],
        cwd=cwd,
        capture_output=True,
        text=True,
        check=False,
    )


class HostDiscoveryTests(unittest.TestCase):
    def test_accepts_the_dns_label_length_boundaries(self):
        hosts = ["a", "a" * 63]
        with tempfile.TemporaryDirectory() as scratch:
            registry = Path(scratch) / "hosts.json"
            registry.write_text(json.dumps(hosts))
            result = discover("--registry", registry)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout), hosts)

    def test_sparse_checkout_needs_only_the_public_inventory_and_helper(self):
        with tempfile.TemporaryDirectory() as scratch:
            root = Path(scratch)
            script = root / ".github/scripts/discover_hosts.py"
            script.parent.mkdir(parents=True)
            shutil.copyfile(DISCOVER, script)
            registry = root / "lib/physical-hosts.json"
            registry.parent.mkdir()
            registry.write_text('["build-node", "snowfall"]')
            result = discover(script=script, cwd=root)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout), ["build-node", "snowfall"])

    def test_missing_or_malformed_inventory_fails_without_a_matrix(self):
        for content in (None, "["):
            with (
                self.subTest(content=content),
                tempfile.TemporaryDirectory() as scratch,
            ):
                registry = Path(scratch) / "hosts.json"
                if content is not None:
                    registry.write_text(content)
                result = discover("--registry", registry)
                self.assertEqual(result.returncode, 2)
                self.assertEqual(result.stdout, "")
                self.assertNotIn("Traceback", result.stderr)

    def test_line_output_preserves_the_inventory_for_shell_consumers(self):
        with tempfile.TemporaryDirectory() as scratch:
            registry = Path(scratch) / "hosts.json"
            registry.write_text('["build-node", "snowfall"]')
            result = discover("--registry", registry, "--format", "lines")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, "build-node\nsnowfall\n")

    def test_discovers_hyphenated_hosts_without_evaluating_the_flake(self):
        with tempfile.TemporaryDirectory() as scratch:
            root = Path(scratch)
            (root / "flake.nix").write_text('throw "private inputs unavailable"\n')
            registry = root / "physical-hosts.json"
            registry.write_text(json.dumps(["build-node", "snowfall"], indent=4))
            result = discover("--registry", registry, cwd=root)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout), ["build-node", "snowfall"])

    def test_invalid_inventory_never_emits_a_partial_matrix(self):
        for hosts in (
            [],
            {},
            ["snowfall", "snowfall"],
            ["snowfall", None],
            ["snowfall", "../private"],
            ["snowfall", "-leading"],
            ["snowfall", "trailing-"],
            ["snowfall", "two words"],
            ["snowfall", "a" * 64],
        ):
            with self.subTest(hosts=hosts), tempfile.TemporaryDirectory() as scratch:
                registry = Path(scratch) / "hosts.json"
                registry.write_text(json.dumps(hosts))
                result = discover("--registry", registry)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(result.stdout, "")


if __name__ == "__main__":
    unittest.main()
