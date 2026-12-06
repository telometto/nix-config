"""Prepare a redacted attempt record; never contact or activate a target."""

import argparse
from datetime import UTC, datetime
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import uuid

from deployment_record import validate


def git(repo, *args):
    return subprocess.check_output(
        ["git", "-C", str(repo), *args], stderr=subprocess.DEVNULL, timeout=15
    )


def prepare(repo, *, toplevel, deployer_closure, tool_version, controller):
    # Only public source identity and lock bytes are read. Do not emit status
    # paths, diffs, remotes, environment, host state or private input contents.
    revision = git(repo, "rev-parse", "HEAD").decode("ascii").strip()
    if git(repo, "status", "--porcelain=v1", "--untracked-files=normal"):
        raise ValueError("dirty source")
    lock = (Path(repo) / "flake.lock").read_bytes()
    if lock != git(repo, "show", "HEAD:flake.lock"):
        raise ValueError("lock mismatch")
    if revision != git(repo, "rev-parse", "HEAD").decode("ascii").strip() or git(
        repo, "status", "--porcelain=v1", "--untracked-files=normal"
    ):
        raise ValueError("source changed")
    now = datetime.now(UTC).isoformat().replace("+00:00", "Z")
    record = {
        "schemaVersion": 1,
        "recordId": str(uuid.uuid4()),
        "recordedAt": now,
        "result": "prepared",
        "source": {
            "revision": revision,
            "dirty": False,
            "lockSha256": hashlib.sha256(lock).hexdigest(),
            "outputAttribute": "nixosConfigurations.blizzard",
        },
        "deployer": {
            "host": "snowfall",
            "tool": "deploy-rs",
            "version": tool_version,
            "closure": deployer_closure,
        },
        "target": {
            "host": "blizzard",
            "system": "x86_64-linux",
            "currentToplevel": None,
            "bootedToplevel": None,
            "generation": None,
        },
        "intended": {"toplevel": toplevel, "images": []},
        "health": [],
        "rollback": {
            "toplevel": None,
            "generation": None,
            "retentionRoot": None,
            "bootEntry": None,
            "verifiedAt": None,
            "trigger": None,
            "result": "unknown",
            "recoveryEvidenceSha256": None,
        },
        "evidence": [],
        "startedAt": now,
        "finishedAt": None,
        "controller": controller,
        "approvalReference": None,
        "observedContainers": [],
        "guests": [],
        "retention": {
            "owner": controller,
            "location": "restricted-evidence-directory",
            "retainUntil": None,
            "independentCopy": "unknown",
        },
    }
    if validate(record):
        raise ValueError("invalid prepared record")
    return record


def publish(record, target):
    target = Path(target)
    fd, temporary = tempfile.mkstemp(prefix=".deployment-prepared-", dir=target.parent)
    try:
        with os.fdopen(fd, "w") as stream:
            json.dump(record, stream, indent=2)
            stream.write("\n")
            stream.flush()
            os.fsync(stream.fileno())
        # Atomic publication without overwriting an existing file or symlink.
        os.link(temporary, target)
        directory = os.open(target.parent, os.O_RDONLY | os.O_DIRECTORY)
        try:
            os.fsync(directory)
        finally:
            os.close(directory)
    finally:
        os.unlink(temporary)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", type=Path, required=True)
    parser.add_argument(
        "--toplevel",
        required=True,
        help="already-built intended NixOS closure; not observed target state",
    )
    parser.add_argument("--deployer-closure", required=True)
    parser.add_argument("--tool-version", required=True)
    parser.add_argument(
        "--controller", required=True, help="redacted operator identifier"
    )
    parser.add_argument(
        "--output",
        type=Path,
        required=True,
        help="new file outside the source checkout",
    )
    args = parser.parse_args()
    try:
        # Writing a record in the checkout would immediately invalidate its
        # clean-source assertion; require the evidence directory elsewhere.
        repo = args.repo.resolve()
        top = Path(git(repo, "rev-parse", "--show-toplevel").decode().strip()).resolve()
        if repo != top or args.output.resolve().is_relative_to(repo):
            raise ValueError("invalid evidence boundary")
        record = prepare(
            repo,
            toplevel=args.toplevel,
            deployer_closure=args.deployer_closure,
            tool_version=args.tool_version,
            controller=args.controller,
        )
        publish(record, args.output)
    except (OSError, ValueError, subprocess.SubprocessError):
        print(
            "Cannot prepare deployment record; require clean committed source, valid metadata and a new external evidence file",
            file=sys.stderr,
        )
        return 1
    print(
        "Prepared deployment record; target observations and acceptance remain unverified"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
