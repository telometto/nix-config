"""Exercise the pinned upstream Borg runner against synthetic external actions."""

import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import unittest

ROOT = Path("/build/microvm-borg-fixture")
SNAPSHOT = ROOT / "state/.zfs/snapshot/fixture"
LIVE = ROOT / "live/guest-vm"


def action(command, args):
    if not (ROOT / ".synthetic-fixture").is_file():
        raise SystemExit("Refusing external action outside the synthetic fixture")
    operation = args[0]
    if command == "stat":
        if operation == "--format=%U":
            print(os.environ.get("FAKE_OWNER", "root"))
        else:
            print(oct(Path(args[1]).stat().st_mode & 0o777)[2:])
        return 0
    event = f"{command}:{operation}"
    with (ROOT / "events").open("a") as stream:
        stream.write(event + "\n")
    if os.environ.get("FAIL_AT") == event:
        return 2
    if os.environ.get("FAIL_ONCE") == event and not (ROOT / "failed-once").exists():
        (ROOT / "failed-once").touch()
        return 2
    if command == "systemctl":
        state = ROOT / "active"
        if operation == "show":
            print("active" if state.exists() else "inactive")
        elif operation == "stop":
            state.unlink(missing_ok=True)
        elif operation == "start":
            state.touch()
        elif operation == "is-active":
            return 0 if state.exists() else 3
    elif command == "zfs":
        if operation == "get":
            print(os.environ.get("FAKE_MOUNTPOINT", str(ROOT / "state")))
        elif operation == "list":
            return 0 if SNAPSHOT.exists() else 1
        elif operation == "snapshot":
            SNAPSHOT.mkdir(parents=True)
            shutil.copytree(LIVE, SNAPSHOT / "guest-vm")
        elif operation == "destroy":
            shutil.rmtree(SNAPSHOT)
    elif command == "borg" and operation == "create":
        if not (ROOT / "active").exists():
            return 20
        paths = [Path(arg) for arg in args if arg.startswith(str(SNAPSHOT))]
        files = sorted(
            str(file.relative_to(SNAPSHOT / "guest-vm"))
            for path in paths
            for file in (path.rglob("*") if path.is_dir() else [path])
            if file.is_file()
        )
        (ROOT / "archive.json").write_text(json.dumps(files))
    if os.environ.get("CANCEL_AT") == event:
        os.kill(os.getppid(), signal.SIGTERM)
    return 0


class BackupLifecycle(unittest.TestCase):
    def setUp(self):
        if ROOT.exists():
            self.assertTrue((ROOT / ".synthetic-fixture").is_file())
            shutil.rmtree(ROOT)
        ROOT.mkdir()
        (ROOT / ".synthetic-fixture").touch()
        (ROOT / "active").touch()
        LIVE.mkdir(parents=True)
        for name in ["app.img", "db.img", "persist.img"]:
            (LIVE / name).write_text("synthetic image\n")
        credentials = ROOT / "credentials"
        credentials.mkdir()
        for name, mode in [
            ("key", 0o600),
            ("known-hosts", 0o644),
            ("passphrase", 0o400),
        ]:
            file = credentials / name
            file.write_text("synthetic credential\n")
            file.chmod(mode)

    def run_backup(self, whole=False, **environment):
        return subprocess.run(
            [os.environ["MICROVM_BORG_WHOLE" if whole else "MICROVM_BORG_SELECTED"]],
            env=os.environ | environment,
            text=True,
            capture_output=True,
            timeout=20,
            check=False,
        )

    def events(self):
        path = ROOT / "events"
        return path.read_text().splitlines() if path.exists() else []

    def assert_recovered(self):
        self.assertTrue((ROOT / "active").exists())
        self.assertFalse(SNAPSHOT.exists())

    def test_selected_images_restart_before_upload(self):
        (LIVE / "bridge.img").write_text("synthetic optional state\n")
        result = self.run_backup()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            json.loads((ROOT / "archive.json").read_text()),
            ["app.img", "db.img", "persist.img"],
        )
        events = self.events()
        self.assertLess(events.index("borg:list"), events.index("systemctl:stop"))
        self.assertLess(
            events.index("systemctl:is-active"), events.index("borg:create")
        )
        self.assert_recovered()

    def test_whole_directory_includes_present_optional_bridge(self):
        (LIVE / "bridge.img").write_text("synthetic optional state\n")
        result = self.run_backup(whole=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("bridge.img", json.loads((ROOT / "archive.json").read_text()))
        self.assert_recovered()

    def test_optional_absence_is_allowed_but_directory_is_rejected(self):
        self.assertEqual(self.run_backup(whole=True).returncode, 0)
        (LIVE / "bridge.img").mkdir()
        self.assertNotEqual(self.run_backup(whole=True).returncode, 0)
        self.assert_recovered()

    def test_credential_and_repository_failures_never_stop_vm(self):
        for environment in [
            {"FAIL_AT": "borg:list"},
            {"FAKE_OWNER": "nobody"},
            {"FAKE_MOUNTPOINT": "/wrong"},
        ]:
            with self.subTest(environment=environment):
                result = self.run_backup(**environment)
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn("systemctl:stop", self.events())
                self.assert_recovered()

    def test_missing_credentials_and_bad_key_permissions_never_stop_vm(self):
        (ROOT / "credentials/key").chmod(0o644)
        self.assertNotEqual(self.run_backup().returncode, 0)
        (ROOT / "credentials/key").unlink()
        self.assertNotEqual(self.run_backup().returncode, 0)
        self.assertNotIn("systemctl:stop", self.events())
        self.assert_recovered()

    def test_intentionally_inactive_vm_stays_inactive(self):
        (ROOT / "active").unlink()
        self.assertNotEqual(self.run_backup().returncode, 0)
        self.assertNotIn("systemctl:start", self.events())
        self.assertFalse((ROOT / "active").exists())

    def test_snapshot_and_upload_failures_preserve_failure_and_recover(self):
        for event in ["systemctl:stop", "zfs:snapshot", "borg:create"]:
            with self.subTest(event=event):
                self.assertNotEqual(self.run_backup(FAIL_AT=event).returncode, 0)
                self.assert_recovered()

    def test_missing_required_image_recovers_without_upload(self):
        (LIVE / "db.img").unlink()
        self.assertNotEqual(self.run_backup().returncode, 0)
        self.assertNotIn("borg:create", self.events())
        self.assert_recovered()

    def test_stale_snapshot_replacement_failure_restores_vm(self):
        SNAPSHOT.mkdir(parents=True)
        result = self.run_backup(FAIL_AT="zfs:destroy")
        self.assertNotEqual(result.returncode, 0)
        self.assertTrue((ROOT / "active").exists())
        self.assertTrue(SNAPSHOT.exists())
        self.assertNotIn("borg:create", self.events())

    def test_restart_is_retried_by_upstream_exit_hook(self):
        self.assertNotEqual(self.run_backup(FAIL_ONCE="systemctl:start").returncode, 0)
        self.assertEqual(self.events().count("systemctl:start"), 2)
        self.assertNotIn("borg:create", self.events())
        self.assert_recovered()

    def test_cleanup_failure_is_not_reported_as_success(self):
        self.assertNotEqual(self.run_backup(FAIL_AT="zfs:destroy").returncode, 0)
        self.assertTrue((ROOT / "active").exists())
        self.assertTrue(SNAPSHOT.exists())

    def test_catchable_cancellation_restores_vm_and_cleans_snapshot(self):
        for event in ["systemctl:stop", "zfs:snapshot", "borg:create"]:
            with self.subTest(event=event):
                result = self.run_backup(CANCEL_AT=event)
                self.assertEqual(result.returncode, 143, result.stderr)
                self.assert_recovered()


if __name__ == "__main__":
    if len(sys.argv) > 1 and sys.argv[1] in {"systemctl", "zfs", "stat", "borg"}:
        raise SystemExit(action(sys.argv[1], sys.argv[2:]))
    unittest.main()
