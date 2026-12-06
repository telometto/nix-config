"""Runtime-file contract, using only synthetic values and temporary paths."""

import importlib.util
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).absolute().parents[1]
SPEC = importlib.util.spec_from_file_location(
    "runtime_environment", ROOT / "lib/runtime-secret-environment.py"
)


class RuntimeEnvironment(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.helper = importlib.util.module_from_spec(SPEC)
        SPEC.loader.exec_module(cls.helper)

    def test_shell_roundtrip_and_no_command_execution(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source, output = root / "synthetic-key", root / "environment"
            for value in [
                "synthetic-base64-key",
                "quote \" apostrophe ' slash \\ $HOME $(touch pwned) `touch pwned` æ 🔐",
            ]:
                source.write_text(value + "\n")
                self.helper.render("PAPERLESS_SECRET_KEY", source, output)
                result = subprocess.run(
                    [
                        "bash",
                        "-c",
                        'source "$1"; printf %s "$PAPERLESS_SECRET_KEY"',
                        "fixture",
                        str(output),
                    ],
                    cwd=root,
                    check=True,
                    text=True,
                    capture_output=True,
                )
                self.assertEqual(result.stdout, value)
                self.assertFalse((root / "pwned").exists())
                self.assertEqual(output.stat().st_mode & 0o777, 0o640)
                self.assertFalse(list(root.glob(".environment-*")))

    def test_invalid_input_preserves_previous_complete_file(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source, output = root / "synthetic-key", root / "environment"
            output.write_text("previous complete generation")
            for value in [
                "",
                "two\nlines",
                "two\rparts",
                "nul\0byte",
                "extra\n\n",
                "\ufeff",
                "\ufdd0",
                "\uffff",
            ]:
                with self.subTest(value=value):
                    source.write_text(value)
                    with self.assertRaises(ValueError):
                        self.helper.render("PAPERLESS_SECRET_KEY", source, output)
                    self.assertEqual(output.read_text(), "previous complete generation")

    def test_missing_input_and_cli_errors_do_not_print_values(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source, output = root / "synthetic-key", root / "environment"
            with self.assertRaises(OSError):
                self.helper.render("APP_SECRET", source, output)
            source.write_text("SYNTHETIC_DO_NOT_PRINT\nsecond line")
            result = subprocess.run(
                [
                    sys.executable,
                    str(SPEC.origin),
                    "APP_SECRET",
                    str(source),
                    str(output),
                ],
                text=True,
                capture_output=True,
                check=False,
            )
            self.assertNotEqual(result.returncode, 0)
            self.assertNotIn("SYNTHETIC_DO_NOT_PRINT", result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
