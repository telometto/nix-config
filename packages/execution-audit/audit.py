"""Bounded, allowlisted audit dispatcher and numeric health records."""

import argparse
import json
import os
import re
import stat
import subprocess
import sys
import time

MAX_LINE = 65536
HEADER = re.compile(
    r"^(?:node=\S+ )?type=SYSCALL msg=audit\(([0-9]+\.[0-9]+):([0-9]+)\): (.*)$"
)
TOKEN = re.compile(r'([^"\s=]+)(?:=(?:"([^"]*)"|([^"\s]*)))?(?:\s+|$)')
NUMBERS = ("pid", "ppid", "uid", "euid", "auid", "ses", "syscall", "exit")
KERNEL = {
    "enabled": "kernel_enabled",
    "pid": "auditd_pid",
    "lost": "kernel_lost",
    "backlog": "kernel_backlog",
    "backlog_limit": "kernel_backlog_limit",
    "rate_limit": "kernel_rate_limit",
}
DISPATCHER = {
    "current plugin queue depth": "dispatcher_depth",
    "max plugin queue depth used": "dispatcher_peak",
    "plugin queue size": "dispatcher_limit",
    "Number of active plugins": "active_plugins",
    "plugin queue overflow detected": "dispatcher_overflow",
    "plugin queueing suspended": "dispatcher_suspended",
}


def emit(output, record):
    output.write(json.dumps({"version": 1, **record}, separators=(",", ":")) + "\n")
    output.flush()


def execution_record(line, key):
    # auditd's default ENRICHED protocol appends interpreted names after ASCII
    # GS without whitespace. Only the original numeric/raw section is trusted.
    line = line.split("\x1d", 1)[0]
    match = HEADER.fullmatch(line)
    if not match:
        return None
    # audit_log_n_string quotes literal bytes without shell escaping.
    fields = {}
    position = 0
    while position < len(match[3]):
        token = TOKEN.match(match[3], position)
        if token is None:
            raise ValueError
        name, quoted, bare = token.groups()
        # Unkeyed LSM annotations, such as (enforce), are not fields.
        if quoted is not None or bare is not None:
            fields[name] = quoted if quoted is not None else bare
        position = token.end()
    if fields.get("key") != key:
        return None
    record = {"event": "execution", "audit_time": match[1], "serial": int(match[2])}
    for field in NUMBERS:
        value = fields[field]
        if not re.fullmatch(r"-?[0-9]{1,20}", value):
            raise ValueError
        record[field] = int(value)
    if fields["success"] not in {"yes", "no"}:
        raise ValueError
    if not re.fullmatch(r"[0-9a-fA-F]{8}", fields["arch"]):
        raise ValueError
    exe = fields["exe"]
    raw_exe = (
        bytes.fromhex(exe)
        if re.fullmatch(r"(?:[0-9a-fA-F]{2})+", exe)
        else exe.encode("utf-8")
    )
    if len(raw_exe) > 4096 or not raw_exe.startswith(b"/") or b"\0" in raw_exe:
        raise ValueError
    try:
        exe = raw_exe.decode("utf-8")
    except UnicodeDecodeError:
        exe = None
    # Legal Linux filename bytes must not erase the rest of the attribution.
    if exe is None or any(ord(c) < 32 for c in exe):
        record["exe_hex"] = raw_exe.hex()
    else:
        record["exe"] = exe
    record.update(arch=fields["arch"], success=fields["success"])
    return record


def filter_stream(source, output, key):
    dropped = 0
    while line := source.readline(MAX_LINE + 1):
        reason = None
        if len(line) > MAX_LINE:
            while line and not line.endswith(b"\n"):
                line = source.readline(MAX_LINE + 1)
            reason = "oversized_record"
        else:
            try:
                record = execution_record(line.decode("utf-8").rstrip("\n"), key)
            except (UnicodeError, ValueError, KeyError):
                reason = "malformed_record"
            else:
                if record is not None:
                    emit(output, record)
        if reason:
            dropped += 1
            emit(
                output,
                {
                    "event": "execution_audit_drop",
                    "reason": reason,
                    "dropped_total": dropped,
                },
            )


def status_record(kernel, state, *, fresh):
    record = {"event": "execution_audit_status", "state_fresh": int(fresh)}
    for line in kernel.splitlines():
        parts = line.split()
        if (
            len(parts) == 2
            and parts[0] in KERNEL
            and re.fullmatch(r"[0-9]{1,20}", parts[1])
        ):
            record[KERNEL[parts[0]]] = int(parts[1])
    if fresh:
        for line in state.splitlines():
            name, sep, value = line.partition(" = ")
            if sep and name in DISPATCHER:
                if value in {"yes", "no"}:
                    record[DISPATCHER[name]] = int(value == "yes")
                elif re.fullmatch(r"[0-9]{1,20}", value):
                    record[DISPATCHER[name]] = int(value)
    required = {*KERNEL.values(), *DISPATCHER.values()}
    record["status_complete"] = int(required.issubset(record) and fresh)
    return record


def read_state(path, *, now=None):
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        with os.fdopen(fd, "rb") as source:
            info = os.fstat(source.fileno())
            age = (time.time() if now is None else now) - info.st_mtime
            if not stat.S_ISREG(info.st_mode) or not 0 <= age <= 180:
                return "", False
            data = source.read(MAX_LINE + 1)
            if len(data) > MAX_LINE:
                return "", False
            return data.decode("utf-8"), True
    except (OSError, UnicodeError):
        return "", False


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    collect = commands.add_parser("filter")
    collect.add_argument("--key", required=True)
    status = commands.add_parser("status")
    status.add_argument("--auditctl", required=True)
    status.add_argument("--state", required=True)
    args = parser.parse_args()
    if args.command == "filter":
        if not re.fullmatch(r"[A-Za-z0-9_]{1,31}", args.key):
            parser.error("invalid audit key")
        filter_stream(sys.stdin.buffer, sys.stdout, args.key)
    else:
        # auditctl -s contains numeric kernel status, not event records. stderr
        # and errors are never copied into the metadata journal.
        try:
            result = subprocess.run(
                [args.auditctl, "-s"], capture_output=True, timeout=10, check=True
            )
            kernel = result.stdout[:MAX_LINE].decode("ascii")
        except (OSError, subprocess.SubprocessError, UnicodeError):
            kernel = ""
        state, fresh = read_state(args.state)
        emit(sys.stdout, status_record(kernel, state, fresh=fresh))


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError):
        print("execution audit collector failed", file=sys.stderr)
        sys.exit(1)
