"""Public contract tests: no host, credential, or deployment access."""

import copy
import importlib.util
import json
from pathlib import Path
import subprocess
import sys
import unittest

ROOT = Path(__file__).absolute().parents[1]
SPEC = importlib.util.spec_from_file_location(
    "deployment_record", ROOT / "packages/deployment-record/deployment_record.py"
)


class RecordContract(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.module = importlib.util.module_from_spec(SPEC)
        SPEC.loader.exec_module(cls.module)
        cls.example = json.loads(
            (ROOT / "docs/examples/deployment-record.json").read_text()
        )

    def test_prepared_record_has_explicit_unknown_runtime_evidence(self):
        self.assertEqual(self.module.validate(self.example), [])
        self.assertIsNone(self.example["target"]["currentToplevel"])
        self.assertEqual(self.example["result"], "prepared")

    def test_success_requires_measured_health_and_retained_rollback(self):
        record = copy.deepcopy(self.example)
        record["result"] = "success"
        self.assertTrue(self.module.validate(record))
        record["finishedAt"] = record["recordedAt"]
        record["approvalReference"] = "synthetic-approval"
        record["deployer"].update(
            version="synthetic-pinned-version", closure=record["intended"]["toplevel"]
        )
        record["evidence"] = [
            {
                "name": kind,
                "kind": kind,
                "sha256": "0" * 64,
                "uri": kind + ".json",
                "revision": record["source"]["revision"],
            }
            for kind in ["evaluation", "build", "ci"]
        ]
        record["retention"]["retainUntil"] = "2027-12-05T12:00:00Z"
        record["health"] = [
            {
                "name": "synthetic",
                "observedAt": record["recordedAt"],
                "result": "pass",
                "phase": "post",
                "vantage": "synthetic-controller",
                "threshold": "synthetic exit status 0",
                "evidenceSha256": None,
            }
        ]
        record["target"].update(
            currentToplevel=record["intended"]["toplevel"],
            bootedToplevel=record["intended"]["toplevel"],
            generation=42,
        )
        record["rollback"].update(
            toplevel=record["intended"]["toplevel"],
            generation=41,
            retentionRoot="/nix/var/nix/gcroots/roadmap/previous",
            bootEntry="nixos-generation-41.conf",
            verifiedAt=record["recordedAt"],
        )
        self.assertEqual(self.module.validate(record), [])
        for field, value in [("closure", None), ("version", "UNVERIFIED")]:
            bad = copy.deepcopy(record)
            bad["deployer"][field] = value
            self.assertTrue(self.module.validate(bad))
        bad = copy.deepcopy(record)
        bad["evidence"] = []
        self.assertTrue(self.module.validate(bad))
        record["target"]["currentToplevel"] += "-different"
        self.assertTrue(self.module.validate(record))
        record["target"]["currentToplevel"] = record["intended"]["toplevel"]
        record["health"][0]["result"] = "fail"
        self.assertTrue(self.module.validate(record))

    def test_rejects_unpinned_images_dirty_source_extra_fields_and_bad_dates(self):
        for path, value in [
            (("intended", "images"), ["docker.io/library/redis:7"]),
            (("source", "dirty"), True),
            (("source", "lockSha256"), "unknown"),
            (("recordedAt",), "yesterday"),
            (("schemaVersion",), 2),
            (("deployer", "password"), "SYNTHETIC_DO_NOT_PRINT"),
        ]:
            with self.subTest(path=path):
                record = copy.deepcopy(self.example)
                target = record
                for key in path[:-1]:
                    target = target[key]
                target[path[-1]] = value
                self.assertTrue(self.module.validate(record))

    def test_cli_diagnostics_do_not_echo_input_values(self):
        record = copy.deepcopy(self.example)
        record["deployer"]["version"] = {"secret": "SYNTHETIC_DO_NOT_PRINT"}
        result = subprocess.run(
            [sys.executable, str(SPEC.origin), "-"],
            input=json.dumps(record),
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("SYNTHETIC_DO_NOT_PRINT", result.stderr + result.stdout)


if __name__ == "__main__":
    unittest.main()
