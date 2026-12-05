"""Bridge keychain initialization with synthetic external GPG/pass actions."""

import os
from pathlib import Path
import shutil
import subprocess
import sys
import unittest

ROOT = Path("/build/proton-bridge-fixture")


def fake(command, args):
    if not (ROOT / ".synthetic").exists():
        raise SystemExit("Refusing action outside synthetic fixture")
    private = Path(os.environ["GNUPGHOME"]) / "synthetic-private-present"
    store = Path(os.environ["PASSWORD_STORE_DIR"])
    if command == "gpg":
        if os.environ.get("FAIL_GPG"):
            return 2
        if "--list-secret-keys" in args:
            requested = args[-1] if "--" in args else "SYNTHETIC_PRIVATE_FINGERPRINT"
            if private.exists() and requested == "SYNTHETIC_PRIVATE_FINGERPRINT":
                print("fpr:::::::::SYNTHETIC_PRIVATE_FINGERPRINT:")
            else:
                return 2 if "--" in args else 0
        elif "--list-keys" in args:
            print("fpr:::::::::SYNTHETIC_PUBLIC_ONLY:")
        elif "--gen-key" in args:
            if os.environ.get("FAIL_GENERATION"):
                return 3
            private.touch()
            with (ROOT / "events").open("a") as stream:
                stream.write("generate\n")
        return 0
    if command == "pass" and args[0] == "init":
        store.mkdir(parents=True, exist_ok=True)
        (store / ".gpg-id").write_text(args[1])
        with (ROOT / "events").open("a") as stream:
            stream.write("initialize\n")
        return 0
    return 2


class BridgeInit(unittest.TestCase):
    def setUp(self):
        if ROOT.exists():
            self.assertTrue((ROOT / ".synthetic").is_file())
            shutil.rmtree(ROOT)
        ROOT.mkdir()
        (ROOT / ".synthetic").touch()
        (ROOT / "state").mkdir()

    def run_init(self, **environment):
        return subprocess.run(
            [os.environ["PROTON_INIT_SCRIPT"]],
            env=os.environ | environment,
            text=True,
            capture_output=True,
            check=False,
        )

    def test_first_start_and_second_start_are_private_and_idempotent(self):
        for _ in range(2):
            result = self.run_init()
            self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            (ROOT / "events").read_text().splitlines(), ["generate", "initialize"]
        )
        for directory in [".gnupg", ".password-store"]:
            self.assertEqual((ROOT / "state" / directory).stat().st_mode & 0o777, 0o700)

    def test_existing_store_without_private_key_is_preserved(self):
        store = ROOT / "state/.password-store"
        store.mkdir()
        (store / "synthetic-state").write_text("preserve existing synthetic state")
        self.assertNotEqual(self.run_init().returncode, 0)
        self.assertEqual(
            (store / "synthetic-state").read_text(), "preserve existing synthetic state"
        )
        self.assertFalse((ROOT / "events").exists())

    def test_existing_private_key_with_unrecognized_store_is_preserved(self):
        gpg = ROOT / "state/.gnupg"
        gpg.mkdir()
        (gpg / "synthetic-private-present").touch()
        store = ROOT / "state/.password-store"
        store.mkdir()
        (store / "synthetic-state").write_text("preserve")
        self.assertNotEqual(self.run_init().returncode, 0)
        self.assertEqual((store / "synthetic-state").read_text(), "preserve")
        self.assertFalse((store / ".gpg-id").exists())

    def test_gpg_and_generation_failure_do_not_initialize_store(self):
        for environment in [{"FAIL_GPG": "1"}, {"FAIL_GENERATION": "1"}]:
            with self.subTest(environment=environment):
                self.assertNotEqual(self.run_init(**environment).returncode, 0)
                self.assertFalse((ROOT / "state/.password-store/.gpg-id").exists())

    def test_unrelated_private_key_does_not_satisfy_existing_recipient(self):
        gpg = ROOT / "state/.gnupg"
        gpg.mkdir()
        (gpg / "synthetic-private-present").touch()
        store = ROOT / "state/.password-store"
        store.mkdir()
        for recipients in [
            "SYNTHETIC_MISSING_RECIPIENT\n",
            "SYNTHETIC_MISSING_RECIPIENT#SYNTHETIC_PRIVATE_FINGERPRINT\n",
            " #SYNTHETIC_PRIVATE_FINGERPRINT\n\t\n",
        ]:
            with self.subTest(recipients=recipients):
                (store / ".gpg-id").write_text(recipients)
                self.assertNotEqual(self.run_init().returncode, 0)
                self.assertEqual((store / ".gpg-id").read_text(), recipients)
                self.assertFalse((ROOT / "events").exists())

    def test_existing_recipient_comments_and_whitespace_are_preserved(self):
        gpg = ROOT / "state/.gnupg"
        gpg.mkdir()
        (gpg / "synthetic-private-present").touch()
        store = ROOT / "state/.password-store"
        store.mkdir()
        (store / "synthetic-state").write_text("preserve")
        for recipients in [
            "SYNTHETIC_PRIVATE_FINGERPRINT#synthetic-owner\n",
            " \tSYNTHETIC_PRIVATE_FINGERPRINT\t \n",
            " \tSYNTHETIC_PRIVATE_FINGERPRINT \t#synthetic-owner\n",
            "\n#synthetic-owner\n \t#another-comment\nSYNTHETIC_PRIVATE_FINGERPRINT\n",
            "\tSYNTHETIC_PRIVATE_FINGERPRINT#synthetic-owner",
        ]:
            with self.subTest(recipients=recipients):
                (store / ".gpg-id").write_text(recipients)
                result = self.run_init()
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual((store / ".gpg-id").read_text(), recipients)
                self.assertEqual((store / "synthetic-state").read_text(), "preserve")
                self.assertFalse((ROOT / "events").exists())

    def test_one_matching_recipient_preserves_multiple_recipient_store(self):
        gpg = ROOT / "state/.gnupg"
        gpg.mkdir()
        (gpg / "synthetic-private-present").touch()
        store = ROOT / "state/.password-store"
        store.mkdir()
        recipients = "SYNTHETIC_MISSING_RECIPIENT\nSYNTHETIC_PRIVATE_FINGERPRINT\n"
        (store / ".gpg-id").write_text(recipients)
        self.assertEqual(self.run_init().returncode, 0)
        self.assertEqual((store / ".gpg-id").read_text(), recipients)


if __name__ == "__main__":
    if len(sys.argv) > 1 and sys.argv[1] in {"gpg", "pass"}:
        raise SystemExit(fake(sys.argv[1], sys.argv[2:]))
    unittest.main()
