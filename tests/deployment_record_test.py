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

    def rolled_back_record(self):
        record = copy.deepcopy(self.example)
        record["result"] = "rolled-back"
        record["finishedAt"] = record["recordedAt"]
        record["rollback"].update(
            toplevel=record["intended"]["toplevel"] + "-previous",
            generation=41,
            trigger="synthetic post-health failure",
            result="pass",
            recoveryEvidenceSha256="0" * 64,
        )
        record["health"] = [
            {
                "name": "synthetic recovery",
                "observedAt": record["recordedAt"],
                "result": "pass",
                "phase": "rollback",
                "vantage": "synthetic-controller",
                "threshold": "synthetic exit status 0",
                "evidenceSha256": None,
            }
        ]
        return record

    def image_record(self, reference):
        record = copy.deepcopy(self.example)
        record["intended"]["images"] = [reference]
        record["observedContainers"] = [
            {
                "workload": "synthetic-container",
                "manifest": reference,
                "platformDigest": "sha256:" + "0" * 64,
                "containerId": "0" * 64,
                "platform": "linux/amd64",
                "observedAt": record["recordedAt"],
            }
        ]
        return record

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

    def test_rolled_back_requires_completion_and_recovery_identity(self):
        record = self.rolled_back_record()
        self.assertEqual(self.module.validate(record), [])
        for path in [
            ("finishedAt",),
            ("rollback", "toplevel"),
            ("rollback", "generation"),
        ]:
            for missing in [False, True]:
                with self.subTest(path=path, missing=missing):
                    bad = copy.deepcopy(record)
                    target = bad
                    for key in path[:-1]:
                        target = target[key]
                    if missing:
                        del target[path[-1]]
                    else:
                        target[path[-1]] = None
                    self.assertTrue(self.module.validate(bad))

    def test_rolled_back_rejects_unsuccessful_recovery(self):
        for result in ["unknown", "fail", "not-needed"]:
            with self.subTest(result=result):
                record = self.rolled_back_record()
                record["rollback"]["result"] = result
                self.assertTrue(self.module.validate(record))
        record = self.rolled_back_record()
        record["health"][0]["result"] = "fail"
        self.assertTrue(self.module.validate(record))

    def test_failed_allows_incomplete_or_unsuccessful_recovery(self):
        for result in ["unknown", "fail"]:
            with self.subTest(result=result):
                record = copy.deepcopy(self.example)
                record["result"] = "failed"
                record["rollback"]["result"] = result
                self.assertEqual(self.module.validate(record), [])

    def test_digest_qualified_images_accept_optional_tags(self):
        for repository in [
            "docker.io/ollama/ollama",
            "docker.io/ollama/ollama:latest",
            "registry.example.test:5000/team/image:release_1.2-3",
        ]:
            with self.subTest(repository=repository):
                record = self.image_record(repository + "@sha256:" + "0" * 64)
                self.assertEqual(self.module.validate(record), [])

    def test_image_fields_reject_mutable_or_malformed_references(self):
        record = self.image_record("docker.io/ollama/ollama@sha256:" + "0" * 64)
        for reference in [
            "docker.io/ollama/ollama:latest",
            "docker.io/ollama/ollama:latest@sha256:" + "0" * 63,
            "docker.io/ollama/ollama:latest@sha256:" + "0" * 65,
            "docker.io/ollama/ollama:latest@sha256:" + "G" * 64,
            "docker.io/ollama/ollama:@sha256:" + "0" * 64,
        ]:
            for field in ["intended", "observedContainers"]:
                with self.subTest(reference=reference, field=field):
                    bad = copy.deepcopy(record)
                    if field == "intended":
                        bad["intended"]["images"] = [reference]
                    else:
                        bad["observedContainers"][0]["manifest"] = reference
                    self.assertTrue(self.module.validate(bad))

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
