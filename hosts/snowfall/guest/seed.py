"""Copy complete Steam installs into an independent library, with Steam closed."""

import ctypes
import fcntl
import os
from pathlib import Path
import re
import stat
import sys
import tempfile

import vdf


def clone(source, target):
    # FICLONE is exposed directly by Python 3.12+. Never fall back to a full copy.
    with source.open("rb") as src, target.open("xb") as dst:
        fcntl.ioctl(dst, fcntl.FICLONE, src.fileno())
        os.fchmod(dst.fileno(), 0o700 if source.stat().st_mode & 0o111 else 0o600)


def copy_install(source, target):
    target.mkdir(mode=0o700)
    for item in source.iterdir():
        mode = item.lstat().st_mode
        # Do not follow symlinks or copy sockets, devices, or common save locations.
        if item.name.lower() in {"saves", "save", "savegames", "saved", "userdata"}:
            continue
        if item.suffix.lower() in {".sav", ".save"}:
            continue
        if stat.S_ISDIR(mode):
            copy_install(item, target / item.name)
        elif stat.S_ISREG(mode):
            clone(item, target / item.name)


# Linux renameat2 is atomic for both files and directories. Never fall back to
# os.rename, which would silently replace a competing file or empty directory.
AT_FDCWD = -100
RENAME_NOREPLACE = 1
renameat2 = ctypes.CDLL(None, use_errno=True).renameat2
renameat2.argtypes = [
    ctypes.c_int,
    ctypes.c_char_p,
    ctypes.c_int,
    ctypes.c_char_p,
    ctypes.c_uint,
]
renameat2.restype = ctypes.c_int


def publish(source, destination):
    if renameat2(
        AT_FDCWD,
        os.fsencode(source),
        AT_FDCWD,
        os.fsencode(destination),
        RENAME_NOREPLACE,
    ):
        error = ctypes.get_errno()
        raise OSError(error, os.strerror(error), destination)


def contents(directory):
    # Renaming the root changes its ctime, but leaves descendants untouched.
    # Include nested edits as well as newly added, replaced or removed files.
    entries = {}
    for child in directory.iterdir():
        info = child.lstat()
        subtree = contents(child) if stat.S_ISDIR(info.st_mode) else None
        entries[child.name] = (info.st_dev, info.st_ino, info.st_ctime_ns, subtree)
    return entries


def rollback(target, output, recovery, original, copied):
    # Detach before checking contents. Keep changed trees outside the
    # temporary directory even if another writer prevents restoration.
    if os.path.lexists(output) or not os.path.samestat(original, target.lstat()):
        return
    publish(target, recovery)
    try:
        current = recovery.lstat()
        unchanged = (
            os.path.samestat(original, current)
            and original.st_mode == current.st_mode
            and original.st_mtime_ns == current.st_mtime_ns
            and contents(recovery) == copied
        )
    except OSError:
        unchanged = False
    # A manifest may have appeared while we detached or inspected the game.
    if unchanged and not os.path.lexists(output):
        # An open directory or file descriptor can still receive writes after
        # the comparison. Never put a published tree back under auto-cleanup.
        print(f"Retained copy for recovery at {recovery}", flush=True)
        return
    try:
        publish(recovery, target)
    except OSError as exc:
        raise OSError(f"guest edits retained at {recovery}: {exc}") from exc


def read_app(manifest):
    with manifest.open(encoding="utf-8") as stream:
        app = vdf.load(stream)["AppState"]
    appid = app["appid"]
    name = app["installdir"]
    if not (
        re.fullmatch(r"[0-9]+", appid)
        and manifest.name == f"appmanifest_{appid}.acf"
        and name not in ("", ".", "..")
        and Path(name).name == name
        and "\\" not in name
    ):
        raise ValueError("invalid app ID or installation directory")
    return app


def seed(manifest, apps):
    if not stat.S_ISREG(manifest.lstat().st_mode):
        return "skipped non-file"
    app = read_app(manifest)
    name = app["installdir"]
    if app["StateFlags"] != "4":
        return "skipped incomplete installation"
    source = manifest.parent / "common" / name
    target = apps / "common" / name
    output = apps / manifest.name
    if os.path.lexists(output):
        if not stat.S_ISREG(output.lstat().st_mode):
            raise ValueError("expected a regular guest manifest")
        guest = read_app(output)
        directory = apps / "common" / guest["installdir"]
        if guest["StateFlags"] != "4" or not stat.S_ISDIR(directory.lstat().st_mode):
            raise ValueError("incomplete guest installation")
        return "kept existing guest installation"
    if os.path.lexists(target):
        raise ValueError(f"missing manifest for existing guest directory {name!r}")
    if not stat.S_ISDIR(source.lstat().st_mode):
        raise ValueError("expected a real game directory")

    # Retain depot metadata, never LastOwner, account settings or launch options.
    fields = (
        "appid",
        "Universe",
        "name",
        "StateFlags",
        "installdir",
        "LastUpdated",
        "SizeOnDisk",
        "buildid",
        "InstalledDepots",
        "SharedDepots",
        "InstallScripts",
    )
    clean = {key: app[key] for key in fields if key in app}
    with tempfile.TemporaryDirectory(dir=apps) as tmp:
        stage = Path(tmp)
        copy_install(source, stage / "game")
        with (stage / "manifest").open("x", encoding="utf-8") as stream:
            vdf.dump({"AppState": clean}, stream, pretty=True)
        game = stage / "game"
        # Pin the inode across both renames so a replacement cannot reuse it.
        fd = os.open(game, os.O_DIRECTORY)
        try:
            original = os.fstat(fd)
            copied = contents(game)
            publish(game, target)
            if not os.path.samestat(original, target.lstat()):
                raise ValueError("game replaced before manifest publication")
            try:
                publish(stage / "manifest", output)
            except FileExistsError:
                # A competing writer may already be using or editing the game.
                raise
            except OSError:
                rollback(
                    target, output, stage.with_suffix(".recovery"), original, copied
                )
                raise
            if not os.path.samestat(original, target.lstat()):
                raise ValueError("game replaced during manifest publication")
        finally:
            os.close(fd)
    return "seeded"


def main(source, library):
    try:
        manifests = sorted(p for p in source.iterdir() if p.match("appmanifest_*.acf"))
    except OSError as exc:
        print(f"cannot list Steam manifests: {exc}", file=sys.stderr)
        return 1
    if not manifests:
        return 0
    apps = library / "steamapps"
    for folder in [apps, apps / "common"]:
        folder.mkdir(mode=0o700, exist_ok=True)
        if folder.is_symlink():
            raise ValueError("refusing linked guest library directory")
    if not stat.S_ISDIR((source / "common").lstat().st_mode):
        raise ValueError("expected a real common directory")
    failed = False
    for manifest in manifests:
        try:
            result = seed(manifest, apps)
        except (OSError, ValueError, SyntaxError, KeyError, TypeError) as exc:
            result = f"failed ({exc})"
            failed = True
        print(f"{manifest.name}: {result}", flush=True)
    return int(failed)


if __name__ == "__main__":
    sys.exit(main(Path(sys.argv[1]), Path(sys.argv[2])))
