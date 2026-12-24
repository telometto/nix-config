"""Use --portable to omit tests requiring a real reflink-capable filesystem."""

import contextlib
import errno
import fcntl
import io
import os
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import vdf

COPIER = Path(__file__).resolve().parents[1] / "hosts/snowfall/guest/seed.py"


PORTABLE = "--portable" in sys.argv
if PORTABLE:
    sys.argv.remove("--portable")


class SeedTest(unittest.TestCase):
    def setUp(self):
        self.main = runpy.run_path(str(COPIER))["main"]
        self.scratch = tempfile.TemporaryDirectory()
        self.addCleanup(self.scratch.cleanup)
        root = Path(self.scratch.name)
        self.source = root / "source"
        self.game = self.source / "common" / "Test Game"
        self.game.mkdir(parents=True)
        self.library = root / "guest"
        self.library.mkdir()
        self.apps = self.library / "steamapps"
        self.copy = self.apps / "common" / self.game.name
        self.manifest(1, self.game.name)
        self.output = self.apps / "appmanifest_1.acf"

    def manifest(self, appid, name, state="4"):
        app = {
            "appid": str(appid),
            "installdir": name,
            "StateFlags": state,
            "LastOwner": "fixture",
            "UserConfig": {"language": "example"},
            "InstalledDepots": {"123": {"manifest": "456"}},
        }
        (self.source / f"appmanifest_{appid}.acf").write_text(
            vdf.dumps({"AppState": app})
        )

    def run_seed(self, expected=0):
        result = subprocess.run(
            [sys.executable, "-I", COPIER, self.source, self.library],
            capture_output=True,
            text=True,
        )
        self.assertEqual(result.returncode, expected, result.stdout + result.stderr)
        return result.stdout + result.stderr

    def test_only_complete_installs_and_public_metadata_are_copied(self):
        original = self.game / "game"
        original.write_bytes(b"payload")
        original.chmod(0o755)
        (self.game.parent / "Incomplete").mkdir()
        self.manifest(2, "Incomplete", "1026")
        (self.source / "compatdata").mkdir()
        (self.game / "SaveGames").mkdir()
        (self.game / "progress.sav").touch()
        (self.game / "link").symlink_to(self.source)

        def fake_reflink(dst, request, src):
            self.assertEqual(request, fcntl.FICLONE)
            dst.write(os.read(src, 1024))

        log = io.StringIO()
        with (
            patch.object(fcntl, "ioctl", side_effect=fake_reflink) as ioctl,
            contextlib.redirect_stdout(log),
        ):
            self.assertEqual(self.main(self.source, self.library), 0, log.getvalue())
        ioctl.assert_called_once()
        self.assertIn("skipped incomplete", log.getvalue())
        self.assertFalse((self.copy.parent / "Incomplete").exists())
        self.assertEqual(list(self.copy.iterdir()), [self.copy / "game"])
        self.assertFalse((self.apps / "compatdata").exists())
        self.assertFalse((self.apps / "appmanifest_2.acf").exists())
        app = vdf.loads((self.apps / "appmanifest_1.acf").read_text())["AppState"]
        self.assertNotIn("LastOwner", app)
        self.assertNotIn("UserConfig", app)
        self.assertEqual(app["InstalledDepots"]["123"]["manifest"], "456")
        copied = self.copy / "game"
        self.assertEqual(copied.stat().st_mode & 0o777, 0o700)
        self.assertEqual(copied.read_bytes(), original.read_bytes())

    @unittest.skipIf(PORTABLE, "requires FICLONE")
    def test_updates_are_independent_and_reruns_do_not_overwrite(self):
        original = self.game / "game"
        original.write_bytes(b"a" * 65536)
        original.chmod(0o755)
        self.assertIn("seeded", self.run_seed())
        copied = self.copy / "game"
        self.assertEqual(copied.read_bytes(), original.read_bytes())
        copied.write_bytes(b"guest update")
        self.assertIn("kept existing", self.run_seed())
        self.assertEqual(copied.read_bytes(), b"guest update")
        self.assertEqual(original.read_bytes(), b"a" * 65536)

    def fail_publication(self, before):
        main = self.main
        publish = main.__globals__["publish"]

        def inject(source, destination):
            before(destination)
            publish(source, destination)

        log = io.StringIO()
        with (
            patch.dict(main.__globals__, publish=inject),
            contextlib.redirect_stdout(log),
        ):
            self.assertEqual(main(self.source, self.library), 1)
        self.assertIn("appmanifest_1.acf: failed", log.getvalue())
        return log.getvalue()

    def test_late_edit_through_open_directory_survives_rollback(self):
        contents = self.main.__globals__["contents"]

        def fail_manifest(dst):
            if dst == self.output:
                self.directory = os.open(self.copy, os.O_DIRECTORY)
                self.addCleanup(os.close, self.directory)
                raise OSError(errno.ENOSPC, "No space left on device")

        def edit_after_snapshot(directory):
            snapshot = contents(directory)
            if directory.suffix == ".recovery":
                fd = os.open(
                    "progress",
                    os.O_WRONLY | os.O_CREAT | os.O_EXCL,
                    0o600,
                    dir_fd=self.directory,
                )
                with os.fdopen(fd, "wb") as stream:
                    stream.write(b"late edit")
            return snapshot

        with patch.dict(self.main.__globals__, contents=edit_after_snapshot):
            log = self.fail_publication(fail_manifest)
        (recovery,) = self.apps.glob("*.recovery")
        self.assertIn(str(recovery), log)
        self.assertEqual((recovery / "progress").read_bytes(), b"late edit")
        self.assertFalse(self.copy.exists())
        self.assertFalse(self.output.exists())
        self.assertIn("seeded", self.run_seed())
        self.assertEqual((recovery / "progress").read_bytes(), b"late edit")

    @unittest.skipIf(PORTABLE, "requires FICLONE")
    def test_retry_after_manifest_rename_failure(self):
        (self.game / "game").write_bytes(b"payload")

        def fail_manifest(dst):
            if dst == self.output:
                raise OSError(errno.ENOSPC, "No space left on device")

        self.fail_publication(fail_manifest)
        self.assertFalse(self.output.exists())
        self.assertFalse(self.copy.exists())
        self.run_seed()
        self.assertTrue(self.output.is_file())
        self.assertEqual((self.copy / "game").read_bytes(), b"payload")

    def test_concurrent_empty_game_is_not_replaced(self):
        def compete(dst):
            if dst == self.copy:
                dst.mkdir()
                self.existing = dst.stat()

        self.fail_publication(compete)
        self.assertTrue(os.path.samestat(self.existing, self.copy.stat()))
        self.assertFalse(self.output.exists())

    def test_concurrent_manifest_and_guest_edits_survive(self):
        data = (self.source / self.output.name).read_bytes()

        def compete(dst):
            if dst == self.output:
                dst.write_bytes(data)
                (self.copy / "progress").write_bytes(b"guest edit")

        self.fail_publication(compete)
        self.assertEqual(self.output.read_bytes(), data)
        self.assertEqual((self.copy / "progress").read_bytes(), b"guest edit")

    def test_game_moved_during_manifest_publication_is_reported(self):
        def move(dst):
            if dst == self.output:
                self.copy.rename(self.apps / "moved")

        self.fail_publication(move)
        self.assertTrue((self.apps / "moved").is_dir())
        self.assertFalse(self.copy.exists())

    def test_game_replaced_during_manifest_publication_is_reported(self):
        def replace(dst):
            if dst == self.output:
                self.copy.rename(self.apps / "moved")
                self.copy.mkdir()
                (self.copy / "progress").touch()

        self.fail_publication(replace)
        self.assertTrue((self.apps / "moved").is_dir())
        self.assertTrue((self.copy / "progress").is_file())

    def test_manifest_arriving_during_detach_recovers_its_game(self):
        data = (self.source / self.output.name).read_bytes()

        def compete(dst):
            if dst == self.output:
                self.published = self.copy.stat()
                raise OSError(errno.EIO, "manifest I/O error")
            if dst.suffix == ".recovery":
                self.output.write_bytes(data)

        self.fail_publication(compete)
        self.assertEqual(self.output.read_bytes(), data)
        self.assertTrue(os.path.samestat(self.published, self.copy.stat()))
        self.assertIn("kept existing", self.run_seed())

    def test_replaced_game_survives_manifest_failure(self):
        def compete(dst):
            if dst == self.output:
                self.copy.rename(self.apps / "moved")
                self.copy.mkdir()
                (self.copy / "progress").touch()
                raise OSError(errno.ENOSPC, "No space left on device")

        self.fail_publication(compete)
        self.assertTrue((self.copy / "progress").is_file())

    def test_nested_guest_edit_survives_manifest_failure(self):
        (self.game / "data").mkdir()

        def compete(dst):
            if dst == self.output:
                (self.copy / "data" / "new").touch()
                raise OSError(errno.ENOSPC, "No space left on device")

        self.fail_publication(compete)
        self.assertTrue((self.copy / "data" / "new").is_file())

    def test_restore_conflict_preserves_both_guest_directories(self):
        def compete(dst):
            if dst == self.output:
                (self.copy / "progress").touch()
                raise OSError(errno.ENOSPC, "No space left on device")
            if dst == self.copy and list(self.apps.glob("*.recovery")):
                dst.mkdir()
                (dst / "other").touch()

        self.fail_publication(compete)
        self.assertTrue((self.copy / "other").is_file())
        (recovery,) = self.apps.glob("*.recovery")
        self.assertTrue((recovery / "progress").is_file())

    def test_guest_manifest_requires_its_own_directory(self):
        self.apps.mkdir()
        data = (
            (self.source / self.output.name)
            .read_text()
            .replace("Test Game", "Guest Game")
        )
        self.output.write_text(data)
        self.manifest(2, "Other")
        (self.game.parent / "Other").mkdir()
        log = self.run_seed(1)
        self.assertIn("appmanifest_1.acf: failed", log)
        self.assertIn("appmanifest_2.acf: seeded", log)
        self.assertEqual(self.output.read_text(), data)
        self.assertFalse(self.copy.exists())
        guest = self.copy.parent / "Guest Game"
        guest.mkdir()
        (guest / "progress").touch()
        self.assertIn("appmanifest_1.acf: kept existing", self.run_seed())
        self.assertEqual(self.output.read_text(), data)
        self.assertTrue((guest / "progress").is_file())
        self.assertFalse(self.copy.exists())

    def test_directory_in_place_of_manifest_is_preserved(self):
        self.copy.mkdir(parents=True)
        self.output.mkdir()
        (self.output / "existing").touch()
        self.assertIn("expected a regular guest manifest", self.run_seed(1))
        self.assertTrue((self.output / "existing").exists())
        self.assertTrue(self.copy.is_dir())

    def test_unpaired_guest_directory_is_reported_and_preserved(self):
        self.copy.mkdir(parents=True)
        existing = self.copy / "game"
        existing.write_bytes(b"guest data")
        self.assertIn("missing manifest", self.run_seed(1))
        self.assertFalse((self.apps / "appmanifest_1.acf").exists())
        self.assertEqual(existing.read_bytes(), b"guest data")

    @unittest.skipIf(os.geteuid() == 0, "root can list unreadable directories")
    def test_unreadable_source_listing_fails(self):
        self.source.chmod(0o111)
        self.addCleanup(self.source.chmod, 0o700)
        self.assertIn("cannot list", self.run_seed(1))
        self.assertFalse(self.copy.exists())

    def test_no_manifests_is_a_successful_no_op(self):
        (self.source / "appmanifest_1.acf").unlink()
        self.game.rmdir()
        self.game.parent.rmdir()
        self.assertEqual(self.run_seed(), "")
        self.assertFalse(self.apps.exists())
        self.game.parent.mkdir()
        (self.source / "appmanifest_2.acf.bak").touch()
        self.assertEqual(self.run_seed(), "")

    def test_linked_common_with_manifests_is_rejected(self):
        other = self.source / "other"
        self.game.parent.rename(other)
        self.game.parent.symlink_to(other)
        self.assertIn("expected a real common directory", self.run_seed(1))
        self.assertFalse(self.copy.exists())

    def test_bad_entries_do_not_prevent_other_installs(self):
        self.manifest(0, "../outside")
        self.manifest(2, "Linked")
        (self.game.parent / "Linked").symlink_to(self.source)
        log = self.run_seed(1)
        self.assertEqual(log.count("failed"), 2)
        self.assertIn("appmanifest_2.acf: failed (expected a real game directory)", log)
        self.assertIn("appmanifest_1.acf: seeded", log)
        self.assertTrue(self.copy.is_dir())
        self.assertFalse((self.apps / "appmanifest_2.acf").exists())

    def test_refuse_linked_destination(self):
        (self.library / "steamapps").symlink_to(self.source)
        self.run_seed(1)
        self.assertFalse((self.source / "common" / "common").exists())


if __name__ == "__main__":
    unittest.main()
