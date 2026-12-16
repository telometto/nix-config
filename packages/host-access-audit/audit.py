"""Bounded host authentication and targeted file audit metadata; never raw records."""

import argparse
import collections
import ipaddress
import json
import os
import re
import shlex
import subprocess
import sys

MAX_LINE = 65536
MAX_PENDING = 256
MAX_PATHS = 64
EVENT_TIMEOUT = 5
HEADER = re.compile(
    r"^(?:node=\S+ )?type=([A-Z_0-9]+) msg=audit\(([0-9]+\.[0-9]+):([0-9]+)\): (.*)$"
)
TOKEN = re.compile(
    r"(?:^|\s)([A-Za-z_][A-Za-z_0-9]*)=(?:\"([^\"]*)\"|'([^']*)'|([^\s]+))"
)
KEYS = {
    "nixcfg_accounting": "login_history",
    "nixcfg_identity": "identity_policy",
    "nixcfg_keys": "authorized_keys",
    "nixcfg_privilege": "privilege_policy",
    "nixcfg_logging": "logging_policy",
}
AUTH_TYPES = {
    "USER_AUTH",
    "USER_ACCT",
    "USER_LOGIN",
    "USER_LOGOUT",
    "USER_START",
    "USER_END",
    "CRED_ACQ",
    "CRED_DISP",
    "CRED_REFR",
    "USER_CHAUTHTOK",
    "USER_MGMT",
    "GRP_MGMT",
    "ADD_USER",
    "DEL_USER",
    "ADD_GROUP",
    "DEL_GROUP",
    "CHUSER_ID",
    "CHGRP_ID",
    "ROLE_ASSIGN",
    "ROLE_REMOVE",
    "USER_CMD",
    "CONFIG_CHANGE",
    "DAEMON_START",
    "DAEMON_END",
    "DAEMON_ABORT",
    "SYSTEM_BOOT",
    "SYSTEM_SHUTDOWN",
    "SERVICE_START",
    "SERVICE_STOP",
}
NUMBERS = (
    "pid",
    "ppid",
    "uid",
    "euid",
    "gid",
    "egid",
    "auid",
    "ses",
    "syscall",
    "exit",
)


def emit(output, value):
    output.write(json.dumps({"version": 1, **value}, separators=(",", ":")) + "\n")
    output.flush()


class AuditValue(str):
    """Keep audit's quoted-literal versus unquoted-hex string encoding."""

    def __new__(cls, value, *, quoted):
        result = super().__new__(cls, value)
        result.quoted = quoted
        return result


def fields(body):
    """Audit nested msg is single quoted; command strings are never interpreted."""
    result = {}
    for match in TOKEN.finditer(body):
        name, double, single, bare = match.groups()
        value = next(v for v in (double, single, bare) if v is not None)
        if name in result:
            raise ValueError
        result[name] = AuditValue(value, quoted=bare is None)
    nested = result.pop("msg", None)
    if nested:
        for name, value in fields(nested).items():
            if name in result and name not in {"pid", "uid", "auid", "ses"}:
                raise ValueError
            result.setdefault(name, value)
    return result


def path_value(value):
    raw = (
        bytes.fromhex(value)
        if not getattr(value, "quoted", False)
        and re.fullmatch(r"(?:[a-fA-F0-9]{2})+", value)
        else value.encode()
    )
    if not raw or len(raw) > 4096 or b"\0" in raw:
        raise ValueError
    try:
        text = raw.decode("utf-8")
        if any(ord(c) < 32 for c in text):
            raise ValueError
    except (UnicodeError, ValueError):
        return {"path_hex": raw.hex()}
    return {"path": text}


def metadata(kind, stamp, serial, values):
    record = {
        "event": "host_auth",
        "audit_type": kind,
        "audit_time": stamp,
        "serial": int(serial),
    }
    for name in NUMBERS:
        if name in values:
            if not re.fullmatch(r"-?[0-9]{1,20}", values[name]):
                raise ValueError
            record[name] = int(values[name])
    for name in ("acct", "terminal"):
        if name in values:
            record[name] = values[name][:256]
    if re.fullmatch(r"[A-Za-z0-9_.:-]{1,64}", values.get("op", "")):
        record["operation"] = values["op"]
    if values.get("key") in KEYS:
        record["target"] = KEYS[values["key"]]
    if values.get("res") in {"success", "failed"}:
        record["result"] = values["res"]
    elif values.get("success") in {"yes", "no"}:
        record["result"] = "success" if values["success"] == "yes" else "failed"
    if values.get("addr") not in {None, "?", "(none)"}:
        try:
            record["source_ip"] = str(ipaddress.ip_address(values["addr"]))
        except ValueError:
            pass
    if "exe" in values:
        for name, value in path_value(values["exe"]).items():
            record["exe" if name == "path" else "exe_hex"] = value
    return record


def file_operation(values):
    mappings = {
        "c000003e": {
            "2": ("open", "a1"),
            "257": ("open", "a2"),
            "76": ("truncate", None),
            "77": ("truncate", None),
            "82": ("rename", None),
            "264": ("rename", None),
            "316": ("rename", None),
            "87": ("unlink", None),
            "263": ("unlink", None),
        },
        "40000003": {
            "5": ("open", "a1"),
            "295": ("open", "a2"),
            "92": ("truncate", None),
            "93": ("truncate", None),
            "38": ("rename", None),
            "302": ("rename", None),
            "353": ("rename", None),
            "10": ("unlink", None),
            "301": ("unlink", None),
        },
    }
    operation, flags_field = mappings.get(values.get("arch"), {}).get(
        values.get("syscall"), ("write_or_attribute", None)
    )
    if flags_field and re.fullmatch(r"[a-fA-F0-9]{1,16}", values.get(flags_field, "")):
        flags = int(values[flags_field], 16)
        operation = (
            "open_truncate"
            if flags & 0x200
            else "open_append"
            if flags & 0x400
            else "open_write"
        )
    return operation


def filter_stream(source, output):
    pending = collections.OrderedDict()
    dropped = 0
    latest = 0

    def drop(reason):
        nonlocal dropped
        dropped += 1
        emit(
            output,
            {"event": "host_audit_drop", "reason": reason, "dropped_total": dropped},
        )

    def finish(identity, reason=None):
        event = pending.pop(identity, None)
        if event is None or event["record"] is False:
            return
        record = event["record"]
        if record is not None:
            for _, path in sorted(event["paths"], key=lambda pair: pair[0]):
                emit(
                    output,
                    {**record, "event": "host_file_path", **event["cwd"], **path},
                )
        if (
            reason
            or record is None
            or (
                event["expected"] is not None
                and event["expected"] != len(event["paths"])
            )
        ):
            drop(reason or "correlation_incomplete")

    while line := source.readline(MAX_LINE + 1):
        reason = None
        if len(line) > MAX_LINE:
            while line and not line.endswith(b"\n"):
                line = source.readline(MAX_LINE + 1)
            reason = "oversized_record"
        else:
            try:
                match = HEADER.fullmatch(
                    line.decode("utf-8").rstrip("\n").split("\x1d", 1)[0]
                )
                if not match:
                    continue
                kind, stamp, serial, body = match.groups()
                if len(stamp) > 32:
                    raise ValueError
                identity = (stamp, serial)
                latest = max(latest, float(stamp))
                for expired in [
                    key for key in pending if float(key[0]) < latest - EVENT_TIMEOUT
                ]:
                    finish(expired, "correlation_timeout")
                if kind in {"EOE", "PROCTITLE"}:
                    finish(identity)
                    continue
                if kind not in AUTH_TYPES | {"SYSCALL", "PATH", "CWD"}:
                    continue
                values = fields(body)
                if kind in {"SYSCALL", "PATH", "CWD"}:
                    if identity not in pending:
                        if len(pending) >= MAX_PENDING:
                            finish(next(iter(pending)), "correlation_overflow")
                        pending[identity] = {
                            "record": None,
                            "paths": [],
                            "cwd": {},
                            "expected": None,
                            "bytes": 0,
                        }
                    event = pending[identity]
                    if kind == "SYSCALL":
                        if event["record"] is not None:
                            raise ValueError
                        if values.get("key") not in KEYS:
                            event.update(record=False, paths=[], cwd={})
                            continue
                        record = metadata(kind, stamp, serial, values)
                        record.update(
                            event="host_file_change", target=KEYS[values["key"]]
                        )
                        record["operation"] = file_operation(values)
                        if re.fullmatch(r"[a-fA-F0-9]{8}", values.get("arch", "")):
                            record["arch"] = values["arch"]
                        if "items" in values:
                            if not re.fullmatch(r"[0-9]{1,6}", values["items"]):
                                raise ValueError
                            event["expected"] = int(values["items"])
                        event["record"] = record
                        emit(output, record)
                        continue
                    if event["record"] is False:
                        continue
                    path = path_value(values["name" if kind == "PATH" else "cwd"])
                    size = sum(len(value.encode()) for value in path.values())
                    if event["bytes"] + size > MAX_LINE or (
                        kind == "PATH" and len(event["paths"]) >= MAX_PATHS
                    ):
                        drop("correlation_overflow")
                        continue
                    if kind == "CWD":
                        if event["cwd"]:
                            raise ValueError
                        # CWD is context, not proof that a dirfd-relative name
                        # resolves beneath it. Never manufacture an absolute path.
                        event["cwd"] = {
                            "cwd" if key == "path" else "cwd_hex": value
                            for key, value in path.items()
                        }
                    else:
                        item = values.get("item", str(len(event["paths"])))
                        if not re.fullmatch(r"[0-9]{1,6}", item):
                            raise ValueError
                        if values.get("nametype") in {
                            "NORMAL",
                            "PARENT",
                            "CREATE",
                            "DELETE",
                            "UNKNOWN",
                        }:
                            path["nametype"] = values["nametype"]
                        event["paths"].append((int(item), path))
                    event["bytes"] += size
                    continue
                record = metadata(kind, stamp, serial, values)
                if kind in {
                    "CONFIG_CHANGE",
                    "DAEMON_START",
                    "DAEMON_END",
                    "DAEMON_ABORT",
                }:
                    record["event"] = "host_audit_control"
                elif kind in {"SYSTEM_BOOT", "SYSTEM_SHUTDOWN"}:
                    record["event"] = "host_lifecycle"
                emit(output, record)
            except (UnicodeError, ValueError, KeyError, RecursionError):
                reason = "malformed_record"
        if reason:
            drop(reason)
    for identity in list(pending):
        finish(identity, "correlation_incomplete")


def watch_rules(watches, arches):
    """Only existing configured paths; skipped paths are reported, never created."""
    rules, missing = [], 0
    for watch in watches:
        path, key = watch["path"], watch["key"]
        if (
            key not in KEYS
            or not re.fullmatch(r"/[A-Za-z0-9_./@+-]+", path)
            or ".." in path.split("/")
        ):
            raise ValueError
        if not os.path.exists(path):
            missing += 1
            continue
        if (
            os.path.isdir(path)
            and os.path.islink(path)
            and not (
                path.startswith("/etc/")
                and os.path.realpath(path).startswith("/nix/store/")
            )
        ):
            # A user-controlled .ssh link must not expand a targeted watch to
            # an arbitrary directory tree. Nix-managed /etc trees are explicit.
            missing += 1
            continue
        field = "dir" if os.path.isdir(path) else "path"
        for arch in arches:
            if arch not in {"b64", "b32"}:
                raise ValueError
            rules.append(
                [
                    "-a",
                    "always,exit",
                    "-F",
                    f"arch={arch}",
                    "-F",
                    f"{field}={path}",
                    "-F",
                    "perm=wa",
                    "-F",
                    f"key={key}",
                ]
            )
    return rules, missing


def canonical_rule(args):
    values = {}
    action = None
    syscalls = "all"
    comparisons = []
    for index, arg in enumerate(args):
        if arg == "-F" and index + 1 < len(args):
            name, _, value = args[index + 1].partition("=")
            values[name] = value
        elif arg == "-k" and index + 1 < len(args):
            values["key"] = args[index + 1]
        elif arg == "-a" and index + 1 < len(args):
            action = args[index + 1]
        elif arg == "-S" and index + 1 < len(args):
            syscalls = args[index + 1]
        elif arg == "-C" and index + 1 < len(args):
            comparisons.append(args[index + 1])
    return (
        action,
        syscalls,
        tuple(sorted(values.items())),
        tuple(sorted(comparisons)),
    )


def install_watches(args):
    with open(args.config) as source:
        config = json.load(source)
    rules, missing = watch_rules(config["watches"], config["arches"])
    current = subprocess.run(
        [args.auditctl, "-l"], capture_output=True, text=True, timeout=10, check=True
    )
    current_rules = [shlex.split(line) for line in current.stdout.splitlines()]
    loaded = {canonical_rule(rule) for rule in current_rules}
    desired = {canonical_rule(rule) for rule in rules}

    def owned(rule):
        return dict(rule[2]).get("key") in KEYS

    failed = 0
    for rule in current_rules:
        canonical = canonical_rule(rule)
        if owned(canonical) and canonical not in desired:
            if not rule or rule[0] != "-a":
                failed += 1
                continue
            result = subprocess.run(
                [args.auditctl, "-d", *rule[1:]], capture_output=True, timeout=10
            )
            failed += int(result.returncode != 0)
    for rule in rules:
        if canonical_rule(rule) not in loaded:
            result = subprocess.run(
                [args.auditctl, *rule], capture_output=True, timeout=10
            )
            failed += int(result.returncode != 0)
    observed = subprocess.run(
        [args.auditctl, "-l"], capture_output=True, text=True, timeout=10, check=True
    )
    confirmed = {
        canonical_rule(shlex.split(line)) for line in observed.stdout.splitlines()
    }
    failed = max(
        failed,
        len(desired - confirmed)
        + sum(owned(rule) and rule not in desired for rule in confirmed),
    )
    emit(
        sys.stdout,
        {
            "event": "host_audit_watches",
            "expected": len(rules),
            "missing": missing,
            "failed": failed,
            "status_complete": int(bool(rules) and not failed),
        },
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("filter")
    watches = sub.add_parser("watches")
    watches.add_argument("--auditctl", required=True)
    watches.add_argument("--config", required=True)
    status = sub.add_parser("status")
    status.add_argument("--helper", required=True)
    status.add_argument("--auditctl", required=True)
    status.add_argument("--state", required=True)
    args = parser.parse_args()
    if args.command == "filter":
        filter_stream(sys.stdin.buffer, sys.stdout)
    elif args.command == "watches":
        install_watches(args)
    else:
        result = subprocess.run(
            [args.helper, "status", "--auditctl", args.auditctl, "--state", args.state],
            capture_output=True,
            timeout=15,
            check=True,
        )
        record = json.loads(result.stdout)
        record["event"] = "host_audit_status"
        emit(sys.stdout, record)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.SubprocessError):
        print("host access audit operation failed", file=sys.stderr)
        sys.exit(1)
