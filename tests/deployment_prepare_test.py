"""Synthetic committed repos and external evidence files; no host observations."""

import hashlib
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).absolute().parents[1]
sys.path.insert(0, str(ROOT / "packages/deployment-record"))
SPEC = importlib.util.spec_from_file_location(
    "prepare", ROOT / "packages/deployment-record/prepare.py"
)
prepare = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(prepare)
CLOSURE = "/nix/store/" + "0" * 32 + "-synthetic"


class PrepareTests(unittest.TestCase):
    def setUp(self):
        self.scratch = tempfile.TemporaryDirectory()
        self.addCleanup(self.scratch.cleanup)
        self.root = Path(self.scratch.name)
        self.repo = self.root / "repo"
        self.repo.mkdir()
        self.env = os.environ | {
            "GIT_CONFIG_GLOBAL": "/dev/null",
            "GIT_CONFIG_NOSYSTEM": "1",
        }
        for args in (
            ["init", "-q"],
            ["config", "user.name", "synthetic"],
            ["config", "user.email", "fixture@example.test"],
        ):
            self.git(*args)
        (self.repo / "flake.lock").write_text('{"synthetic":true}\n')
        self.git("add", "flake.lock")
        self.git("-c", "commit.gpgsign=false", "commit", "-qm", "synthetic source")

    def git(self, *args):
        return subprocess.check_output(
            ["git", "-C", str(self.repo), *args],
            env=self.env,
            stderr=subprocess.DEVNULL,
        ).strip()

    def record(self):
        return prepare.prepare(
            self.repo,
            toplevel=CLOSURE,
            deployer_closure=CLOSURE,
            tool_version="synthetic-pinned",
            controller="fixture-operator",
        )

    def test_clean_record_matches_source_and_never_claims_runtime_acceptance(self):
        record = self.record()
        self.assertEqual(
            record["source"]["revision"], self.git("rev-parse", "HEAD").decode()
        )
        self.assertEqual(
            record["source"]["lockSha256"],
            hashlib.sha256((self.repo / "flake.lock").read_bytes()).hexdigest(),
        )
        self.assertEqual(record["result"], "prepared")
        self.assertIsNone(record["target"]["generation"])
        self.assertEqual(record["health"], [])
        self.assertEqual(record["evidence"], [])

    def test_tracked_and_untracked_changes_are_rejected(self):
        (self.repo / "flake.lock").write_text("SYNTHETIC_SECRET")
        with self.assertRaises(ValueError):
            self.record()
        self.git("checkout", "--", "flake.lock")
        (self.repo / "untracked").write_text("SYNTHETIC_SECRET")
        with self.assertRaises(ValueError):
            self.record()

    def test_publication_is_private_atomic_and_never_overwrites(self):
        output = self.root / "receipt.json"
        prepare.publish(self.record(), output)
        self.assertEqual(output.stat().st_mode & 0o777, 0o600)
        original = output.read_bytes()
        with self.assertRaises(FileExistsError):
            prepare.publish(self.record(), output)
        self.assertEqual(output.read_bytes(), original)
        self.assertFalse(list(self.root.glob(".deployment-prepared-*")))

    def test_cli_rejects_source_output_and_never_echoes_dirty_content(self):
        args = [
            sys.executable,
            "-B",
            str(SPEC.origin),
            "--repo",
            str(self.repo),
            "--toplevel",
            CLOSURE,
            "--deployer-closure",
            CLOSURE,
            "--tool-version",
            "synthetic",
            "--controller",
            "fixture",
            "--output",
        ]
        for target in (self.repo / "receipt.json", self.root / "receipt.json"):
            (self.repo / "untracked").write_text("SYNTHETIC_SECRET")
            result = subprocess.run(
                args + [str(target)], env=self.env, capture_output=True, text=True
            )
            self.assertNotEqual(result.returncode, 0)
            self.assertNotIn("SYNTHETIC_SECRET", result.stdout + result.stderr)
            self.assertFalse(target.exists())

    def test_packaged_cli_prepares_a_new_external_record(self):
        program = os.environ.get("DEPLOYMENT_PREPARE_BINARY")
        command = [program] if program else [sys.executable, "-B", str(SPEC.origin)]
        output = self.root / "prepared.json"
        result = subprocess.run(
            command
            + [
                "--repo",
                str(self.repo),
                "--toplevel",
                CLOSURE,
                "--deployer-closure",
                CLOSURE,
                "--tool-version",
                "synthetic",
                "--controller",
                "fixture",
                "--output",
                str(output),
            ],
            env=self.env,
            capture_output=True,
            text=True,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(output.read_text())["result"], "prepared")
        self.assertEqual(output.stat().st_mode & 0o777, 0o600)


if __name__ == "__main__":
    unittest.main()
