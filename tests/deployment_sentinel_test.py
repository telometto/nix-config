"""Exercise only the pinned waiter, with synthetic paths and no activation."""

import argparse
from pathlib import Path
import subprocess
import tempfile
import unittest


class DeploymentSentinels(unittest.TestCase):
    def test_shared_tmp_cannot_signal_private_waiter(self):
        closure_hash = "0" * 32
        closure = f"/nix/store/{closure_hash}-sentinel-fixture"
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            shared = root / "tmp"
            shared.mkdir(mode=0o1777)
            shared.chmod(0o1777)
            private = root / SETTINGS.temp_path.lstrip("/")
            private.mkdir(mode=0o700, parents=True, exist_ok=True)

            def wait(path):
                return subprocess.run(
                    [
                        SETTINGS.activator,
                        "wait",
                        "--temp-path",
                        str(path),
                        "--activation-timeout",
                        "1",
                        closure,
                    ],
                    capture_output=True,
                    text=True,
                    timeout=10,
                )

            for kind, expected in (("canary", 0), ("cancel", 1)):
                with self.subTest(sentinel=kind):
                    name = f"deploy-rs-{kind}-{closure_hash}"
                    forged = shared / name
                    forged.touch()
                    try:
                        result = wait(private)
                        self.assertEqual(result.returncode, 1, result.stderr)
                        self.assertIn("Timeout elapsed", result.stderr)
                        self.assertTrue(forged.exists())
                    finally:
                        forged.unlink(missing_ok=True)

                    # Positive control: the same waiter still accepts private signals.
                    trusted = private / name
                    trusted.touch()
                    result = wait(private)
                    self.assertEqual(result.returncode, expected, result.stderr)
                    if kind == "cancel":
                        self.assertIn("Activation cancelled", result.stderr)
                    trusted.unlink(missing_ok=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--activator", required=True)
    parser.add_argument("--temp-path", required=True)
    SETTINGS = parser.parse_args()
    unittest.main(argv=[__file__])
