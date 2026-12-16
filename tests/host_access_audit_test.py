"""Host audit privacy, attribution, custody and failure-boundary regressions."""

import importlib.util
import contextlib
import io
import itertools
import json
import shlex
import sys
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

ROOT = Path(__file__).absolute().parents[1]
sys.path.insert(0, str(ROOT / "packages/security-log-archive"))
import access  # noqa: E402
import archive  # noqa: E402
from model import GIB, Spool, normalize  # noqa: E402

spec = importlib.util.spec_from_file_location(
    "host_audit", ROOT / "packages/host-access-audit/audit.py"
)
host_audit = importlib.util.module_from_spec(spec)
spec.loader.exec_module(host_audit)


def raw(kind, body="", serial=7):
    return f"type={kind} msg=audit(1800000000.123:{serial}): {body}\n"


def filtered(lines):
    out = io.StringIO()
    host_audit.filter_stream(io.BytesIO("".join(lines).encode()), out)
    return [json.loads(line) for line in out.getvalue().splitlines()]


def entry(value, **values):
    return {
        "__CURSOR": "fixture-cursor",
        "__REALTIME_TIMESTAMP": "1800000000123000",
        "_BOOT_ID": "boot-1",
        "_UID": "0",
        "_PID": "50",
        "_AUDIT_LOGINUID": "1000",
        "_AUDIT_SESSION": "9",
        "_SYSTEMD_UNIT": "auditd.service",
        "SYSLOG_IDENTIFIER": "host-access-audit",
        "MESSAGE": json.dumps(value),
        **values,
    }


class ParserTests(unittest.TestCase):
    def test_watch_reconfiguration_removes_only_obsolete_owned_rules(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name in ("first", "second"):
                (root / name).mkdir()
            config = root / "watches.json"
            unrelated = shlex.split(
                "-a always,exit -F arch=b64 -F path=/unrelated -F key=other"
            )
            loaded = [unrelated]
            refuse_removal = False

            def run(command, **kwargs):
                args = command[1:]
                if args == ["-l"]:
                    return SimpleNamespace(
                        returncode=0,
                        stdout="\n".join(shlex.join(rule) for rule in loaded),
                    )
                if args[0] == "-a":
                    loaded.append(args)
                elif args[0] == "-d":
                    if refuse_removal:
                        return SimpleNamespace(returncode=1)
                    loaded.remove(["-a", *args[1:]])
                else:
                    self.fail(f"Unexpected auditctl operation: {args[0]}")
                return SimpleNamespace(returncode=0)

            def reconcile(name):
                config.write_text(
                    json.dumps(
                        {
                            "arches": ["b64"],
                            "watches": [
                                {"path": str(root / name), "key": "nixcfg_keys"}
                            ],
                        }
                    )
                )
                output = io.StringIO()
                with contextlib.redirect_stdout(output):
                    host_audit.install_watches(
                        SimpleNamespace(config=str(config), auditctl="auditctl-fixture")
                    )
                return json.loads(output.getvalue())

            with patch.object(host_audit.subprocess, "run", side_effect=run):
                reconcile("first")
                self.assertEqual(reconcile("second")["failed"], 0)
                self.assertEqual(len(loaded), 2)
                self.assertIn(unrelated, loaded)
                self.assertTrue(
                    any(f"dir={root / 'second'}" in rule for rule in loaded)
                )
                refuse_removal = True
                report = reconcile("first")
                self.assertGreater(report["failed"], 0)
                self.assertEqual(report["status_complete"], 0)

    def test_append_truncate_and_rotation_classification_excludes_registers(self):
        for values, expected in [
            ({"arch": "c000003e", "syscall": "257", "a2": "441"}, "open_append"),
            ({"arch": "c000003e", "syscall": "257", "a2": "241"}, "open_truncate"),
            ({"arch": "40000003", "syscall": "295", "a2": "241"}, "open_truncate"),
            ({"arch": "c000003e", "syscall": "82"}, "rename"),
            ({"arch": "c000003e", "syscall": "257"}, "open"),
            ({"arch": "unknown", "syscall": "257"}, "write_or_attribute"),
        ]:
            self.assertEqual(host_audit.file_operation(values), expected)

    def test_authentication_fields_and_result_without_payload(self):
        records = filtered(
            [
                raw(
                    "USER_AUTH",
                    'pid=3 uid=0 auid=1000 ses=9 msg=\'op=PAM:authentication acct="zeno" exe="/bin/login" addr=192.0.2.1 terminal=tty1 res=success cmd=SECRET token=SECRET\'',
                )
            ]
        )
        self.assertEqual(len(records), 1)
        value = records[0]
        self.assertEqual(
            (value["acct"], value["auid"], value["uid"], value["ses"]),
            ("zeno", 1000, 0, 9),
        )
        self.assertEqual(
            (value["result"], value["source_ip"]), ("success", "192.0.2.1")
        )
        self.assertNotIn("SECRET", json.dumps(value))

    def test_privilege_account_and_daemon_events(self):
        for kind in (
            "USER_CMD",
            "USER_CHAUTHTOK",
            "ADD_USER",
            "DEL_USER",
            "GRP_MGMT",
            "USER_START",
            "USER_END",
            "CONFIG_CHANGE",
            "DAEMON_ABORT",
            "SYSTEM_BOOT",
        ):
            with self.subTest(kind=kind):
                value = filtered(
                    [
                        raw(
                            kind,
                            "uid=0 auid=1000 ses=2 msg='acct=\"target\" cmd=SECRET res=failed'",
                        )
                    ]
                )[0]
                self.assertEqual(value["audit_type"], kind)
                self.assertNotIn("SECRET", json.dumps(value))

    def test_targeted_writes_keep_login_and_effective_ids_and_correlate_paths(self):
        syscall = 'arch=c000003e syscall=257 success=yes exit=3 ppid=4 pid=5 auid=1000 uid=0 euid=0 ses=9 exe="/bin/editor" key="nixcfg_keys" a0=SECRET'
        records = filtered(
            [
                raw("SYSCALL", syscall),
                raw(
                    "SYSCALL",
                    syscall.replace("nixcfg_keys", "nixcfg_accounting"),
                    serial=8,
                ),
                raw("PATH", 'name="/etc/ssh/authorized_keys.d/test" nametype=CREATE'),
                raw("PROCTITLE", "proctitle=SECRET"),
                raw("EXECVE", 'argc=2 a0="SECRET"'),
                raw("EOE"),
                raw("PATH", 'name="/must-not-correlate"'),
                raw("PATH", 'name="/var/log/wtmp" nametype=DELETE', serial=8),
                raw("EOE", serial=8),
            ]
        )
        self.assertEqual(
            [r["event"] for r in records],
            [
                "host_file_change",
                "host_file_change",
                "host_file_path",
                "host_file_path",
                "host_audit_drop",
            ],
        )
        self.assertEqual(
            [r["target"] for r in records if "target" in r],
            ["authorized_keys", "login_history", "authorized_keys", "login_history"],
        )
        self.assertEqual(records[-1]["reason"], "correlation_incomplete")
        self.assertEqual(
            (records[0]["auid"], records[0]["uid"], records[0]["euid"]), (1000, 0, 0)
        )
        self.assertNotIn("SECRET", json.dumps(records))

    def test_ordinary_appends_are_not_labelled_tampering(self):
        value = filtered(
            [
                raw(
                    "SYSCALL",
                    'syscall=1 uid=0 auid=4294967295 exe="/bin/login" key="nixcfg_accounting" success=yes',
                )
            ]
        )[0]
        self.assertEqual(value["event"], "host_file_change")
        self.assertNotIn("tamper", json.dumps(value))

    def test_unrelated_exec_rules_are_ignored(self):
        self.assertEqual(
            filtered(
                [
                    raw("SYSCALL", 'key="nixconfig_exec" a0=SECRET'),
                    raw("EXECVE", "a0=SECRET"),
                ]
            ),
            [],
        )

    def test_lossless_binary_path_without_argument_capture(self):
        records = filtered(
            [
                raw("SYSCALL", 'key="nixcfg_keys"'),
                raw("PATH", "name=2f746d702fff nametype=CREATE"),
            ]
        )
        self.assertEqual(records[1]["path_hex"], "2f746d702fff")

    def test_quoted_hex_filenames_are_literal_and_bare_hex_is_decoded(self):
        for token, expected in (
            ('"6162"', "6162"),
            ('"deadbeef"', "deadbeef"),
            ('"0000"', "0000"),
            ("6162", "ab"),
        ):
            with self.subTest(token=token):
                records = filtered(
                    [
                        raw("SYSCALL", 'key="nixcfg_keys"'),
                        raw("PATH", f"name={token} nametype=CREATE"),
                        raw("EOE"),
                    ]
                )
                self.assertEqual(records[1]["path"], expected)
                self.assertNotIn("path_hex", records[1])
                self.assertNotIn("host_audit_drop", [r["event"] for r in records])

    def test_relative_path_context_survives_every_record_order_and_search(self):
        for cwd in ("/root/.ssh", "/home/fixture/.ssh"):
            parts = [
                raw("SYSCALL", 'key="nixcfg_keys" items=1 uid=0 auid=1000 a0=SECRET'),
                raw("CWD", f'cwd="{cwd}"'),
                raw("PATH", 'item=0 name="authorized_keys" nametype=NORMAL'),
            ]
            for order in itertools.permutations(parts):
                with self.subTest(cwd=cwd, order=order):
                    records = filtered([*order, raw("EOE")])
                    paths = [r for r in records if r["event"] == "host_file_path"]
                    self.assertEqual(len(paths), 1)
                    searched = access.project(
                        normalize(entry(paths[0]), "snowfall"), host_security=True
                    )
                    self.assertEqual(searched["path"], "authorized_keys")
                    self.assertEqual(searched["cwd"], cwd)
                    self.assertNotIn("SECRET", json.dumps(records))
                    self.assertFalse(
                        any(r["event"] == "host_audit_drop" for r in records)
                    )

    def test_path_before_syscall_keeps_attribution_when_events_interleave(self):
        records = filtered(
            [
                raw("PATH", 'item=0 name="first"', serial=1),
                raw("CWD", 'cwd="/root/.ssh"', serial=2),
                raw("SYSCALL", 'key="nixcfg_keys" items=1 uid=1000', serial=1),
                raw("PATH", 'item=0 name="second"', serial=2),
                raw("CWD", 'cwd="/home/fixture/.ssh"', serial=1),
                raw("SYSCALL", 'key="nixcfg_privilege" items=1 uid=0', serial=2),
                raw("EOE", serial=2),
                raw("EOE", serial=1),
            ]
        )
        paths = {r["path"]: r for r in records if r["event"] == "host_file_path"}
        self.assertEqual(set(paths), {"first", "second"})
        self.assertEqual(
            (paths["first"]["cwd"], paths["first"]["uid"], paths["first"]["target"]),
            ("/home/fixture/.ssh", 1000, "authorized_keys"),
        )
        self.assertEqual(
            (paths["second"]["cwd"], paths["second"]["uid"], paths["second"]["target"]),
            ("/root/.ssh", 0, "privilege_policy"),
        )

    def test_oversized_malformed_and_correlation_loss_are_visible_and_recover(self):
        out = io.StringIO()
        source = io.BytesIO(
            b"x" * (host_audit.MAX_LINE + 20)
            + b"\n"
            + b"\xff\n"
            + raw("USER_LOGIN", "uid=1000").encode()
        )
        host_audit.filter_stream(source, out)
        values = [json.loads(line) for line in out.getvalue().splitlines()]
        self.assertEqual(
            [v["event"] for v in values],
            ["host_audit_drop", "host_audit_drop", "host_auth"],
        )
        with patch.object(host_audit, "MAX_PENDING", 1):
            values = filtered(
                [raw("SYSCALL", 'key="nixcfg_keys"', serial=n) for n in (1, 2)]
            )
        self.assertIn("correlation_overflow", [r.get("reason") for r in values])
        self.assertEqual(values[-1]["reason"], "correlation_incomplete")

    def test_incomplete_events_expire_with_visible_loss_and_stream_recovers(self):
        for suffix in (
            [raw("EOE")],
            [],
            [
                raw("USER_LOGIN", "uid=1000", serial=8).replace(
                    "1800000000.123", "1800000010.123"
                )
            ],
        ):
            with self.subTest(suffix=suffix):
                records = filtered([raw("PATH", 'name="orphan"'), *suffix])
                drops = [r for r in records if r["event"] == "host_audit_drop"]
                self.assertEqual(len(drops), 1)
                sealed = normalize(entry(drops[0]), "snowfall")
                self.assertIn(
                    sealed["data"]["reason"],
                    {"correlation_incomplete", "correlation_timeout"},
                )
                self.assertFalse(any(r["event"] == "host_file_path" for r in records))

    def test_path_buffers_are_bounded_before_syscall_and_unrelated_keys_are_quiet(self):
        parts = [raw("PATH", f'item={n} name="file-{n}"') for n in range(65)]
        records = filtered(
            [
                *parts,
                raw("SYSCALL", 'key="nixcfg_keys" items=65'),
                raw("EOE"),
                raw("USER_LOGIN", "uid=1000", serial=8),
            ]
        )
        self.assertEqual(
            [r["path"] for r in records if r["event"] == "host_file_path"],
            [f"file-{n}" for n in range(64)],
        )
        self.assertIn("correlation_overflow", [r.get("reason") for r in records])
        self.assertEqual(records[-1]["event"], "host_auth")
        self.assertEqual(
            filtered(
                [parts[0], raw("SYSCALL", 'key="unrelated"'), parts[1], raw("EOE")]
            ),
            [],
        )

    def test_path_byte_budget_reports_loss_and_preserves_bounded_evidence(self):
        records = filtered(
            [
                *(
                    raw("PATH", f'item={n} name="/' + "x" * 4095 + '"')
                    for n in range(20)
                ),
                raw("SYSCALL", 'key="nixcfg_keys" items=20'),
                raw("EOE"),
            ]
        )
        paths = [r for r in records if r["event"] == "host_file_path"]
        self.assertEqual(len(paths), 16)
        self.assertEqual(len(paths[0]["path"]), 4096)
        self.assertIn("correlation_overflow", [r.get("reason") for r in records])
        self.assertEqual(records[-1]["reason"], "correlation_incomplete")

    def test_binary_cwd_and_proctitle_completion_preserve_only_metadata(self):
        records = filtered(
            [
                raw("PATH", 'name="relative"'),
                raw("CWD", "cwd=2f746d702fff"),
                raw("SYSCALL", 'key="nixcfg_keys" items=1'),
                raw("PROCTITLE", "proctitle=SECRET"),
            ]
        )
        searched = access.project(
            normalize(entry(records[1]), "snowfall"), host_security=True
        )
        self.assertEqual(
            (searched["path"], searched["cwd_hex"]), ("relative", "2f746d702fff")
        )
        self.assertEqual(len(records), 2)
        self.assertNotIn("SECRET", json.dumps(records))

    def test_duplicate_nested_attribution_cannot_override_trusted_outer_ids(self):
        value = filtered(
            [raw("USER_AUTH", "uid=0 msg='uid=999 acct=test res=failed'")]
        )[0]
        self.assertEqual(value["uid"], 0)

    def test_enriched_fields_do_not_replace_raw_ids(self):
        value = filtered([raw("USER_LOGIN", "uid=1000\x1dUID=SECRET")])[0]
        self.assertEqual(value["uid"], 1000)
        self.assertNotIn("SECRET", json.dumps(value))

    def test_missing_watches_are_reported_without_creating_files(self):
        with tempfile.TemporaryDirectory() as directory:
            path = str(Path(directory) / "absent")
            rules, missing = host_audit.watch_rules(
                [{"path": path, "key": "nixcfg_keys"}], ["b64"]
            )
            self.assertEqual((rules, missing), ([], 1))
            self.assertFalse(Path(path).exists())
            Path(path).touch()
            rules, missing = host_audit.watch_rules(
                [{"path": path, "key": "nixcfg_keys"}], ["b64", "b32"]
            )
            self.assertEqual((len(rules), missing), (2, 0))

    def test_directory_link_cannot_expand_targeted_scope(self):
        with tempfile.TemporaryDirectory() as directory:
            link = Path(directory) / "ssh"
            link.symlink_to("/", target_is_directory=True)
            rules, missing = host_audit.watch_rules(
                [{"path": str(link), "key": "nixcfg_keys"}], ["b64"]
            )
            self.assertEqual((rules, missing), ([], 1))

    def test_watch_installation_is_idempotent_and_checks_actual_rule_semantics(self):
        expected = shlex.split(
            "-a always,exit -F arch=b64 -F path=/var/log/wtmp -F perm=wa -F key=nixcfg_accounting"
        )
        installed = shlex.split(
            "-a always,exit -F arch=b64 -S all -F path=/var/log/wtmp -F perm=wa -k nixcfg_accounting"
        )
        self.assertEqual(
            host_audit.canonical_rule(expected), host_audit.canonical_rule(installed)
        )
        self.assertNotEqual(
            host_audit.canonical_rule(expected),
            host_audit.canonical_rule([*installed, "-F", "auid=1000"]),
        )
        self.assertNotEqual(
            host_audit.canonical_rule(expected),
            host_audit.canonical_rule([*installed, "-C", "uid!=euid"]),
        )
        for change in ("never,exit", "always,task"):
            self.assertNotEqual(
                host_audit.canonical_rule(expected),
                host_audit.canonical_rule(
                    [change if x == "always,exit" else x for x in installed]
                ),
            )


class ProjectionTests(unittest.TestCase):
    def test_caller_selected_tags_cannot_forge_daemon_identity(self):
        for identifier, message in (
            ("sshd", "Accepted publickey for root from 192.0.2.123 port 40123 ssh2"),
            ("sshd-session", "pam_unix(sshd:session): session opened for user root"),
            ("sudo", "root : TTY=pts/0 ; USER=root ; COMMAND=/bin/id SECRET"),
            ("sudo-rs", "root : TTY=pts/0 ; USER=root ; COMMAND=/bin/id SECRET"),
        ):
            for uid in ("1000", "", "unknown"):
                with self.subTest(identifier=identifier, uid=uid):
                    sealed = normalize(
                        entry(
                            {},
                            _UID=uid,
                            _SYSTEMD_UNIT="user@1000.service",
                            SYSLOG_IDENTIFIER=identifier,
                            MESSAGE=message,
                        ),
                        "snowfall",
                    )
                    self.assertEqual(sealed["source"], "unparsed")
                    self.assertEqual(sealed["data"], {})
                    searched = access.project(sealed, host_security=True)
                    self.assertNotEqual(searched["source"], "host")
                    self.assertNotIn("identity", searched)
                    self.assertNotIn("SECRET", json.dumps(sealed))

    def test_untrusted_legacy_daemon_records_are_not_projected_as_host_evidence(self):
        for source in ("ssh", "sudo"):
            with self.subTest(source=source):
                sealed = normalize(
                    entry({"version": 1, "event": "host_auth"}), "snowfall"
                )
                sealed.update(source=source, uid="1000", data={"user": "root"})
                self.assertIsNone(access.project(sealed, host_security=True))

    def test_root_daemon_reports_survive_scanner_and_session_units(self):
        for identifier, unit, message, event in (
            (
                "sshd",
                "sshd.service",
                "Accepted publickey for zeno from 192.0.2.1 port 1234 ssh2",
                "ssh_accepted",
            ),
            (
                "sshd-session",
                "sandfly-sshd@1-scanner.service",
                "Accepted publickey for sandfly from 192.0.2.2 port 1234 ssh2",
                "ssh_accepted",
            ),
            (
                "sshd-session",
                "session-9.scope",
                "pam_unix(sshd:session): session opened for user zeno",
                "ssh_session_opened",
            ),
            (
                "sudo",
                "session-9.scope",
                "zeno : TTY=pts/0 ; USER=root ; COMMAND=/bin/id SECRET",
                "sudo_activity",
            ),
            (
                "sudo-rs",
                "user@1000.service",
                "zeno : TTY=pts/0 ; USER=root ; COMMAND=/bin/id SECRET",
                "sudo_activity",
            ),
        ):
            with self.subTest(identifier=identifier, unit=unit):
                sealed = normalize(
                    entry(
                        {},
                        _SYSTEMD_UNIT=unit,
                        SYSLOG_IDENTIFIER=identifier,
                        MESSAGE=message,
                    ),
                    "snowfall",
                )
                searched = access.project(sealed, host_security=True)
                self.assertEqual(searched["event"], event)
                self.assertEqual(searched["identity_source"], "daemon_report")
                self.assertNotIn("SECRET", json.dumps(searched))

    def test_trusted_unit_and_identifier_and_second_allowlist(self):
        event = {
            "version": 1,
            "event": "host_auth",
            "auid": 1000,
            "uid": 0,
            "acct": "zeno",
            "result": "failed",
            "cmd": "SECRET",
            "MESSAGE": "SECRET",
        }
        sealed = normalize(entry(event), "snowfall")
        self.assertEqual(sealed["source"], "host_audit")
        self.assertNotIn("SECRET", json.dumps(sealed))
        self.assertIsNone(access.project(sealed))
        searched = access.project(sealed, host_security=True)
        self.assertEqual(
            (
                searched["source"],
                searched["auid"],
                searched["uid"],
                searched["journal_login_uid"],
            ),
            ("host", 1000, 0, "1000"),
        )
        self.assertEqual(searched["event_id"], sealed["id"])
        self.assertIsNone(
            normalize(entry(event, _SYSTEMD_UNIT="user@1000.service"), "snowfall")
        )
        wrong_kind = normalize(
            entry({**event, "event": "host_audit_status"}), "snowfall"
        )
        self.assertEqual(wrong_kind["source"], "unparsed")

    def test_boot_and_crash_context_has_no_raw_messages(self):
        for message, expected in (
            ("Linux version 7.0 SECRET", "kernel_boot"),
            ("Kernel panic - not syncing: SECRET", "kernel_panic"),
            ("Out of memory: Killed process 1 SECRET", "kernel_oom"),
        ):
            value = normalize(
                entry({}, _SYSTEMD_UNIT="", _TRANSPORT="kernel", MESSAGE=message),
                "snowfall",
            )
            self.assertEqual(value["event"], expected)
            self.assertNotIn("SECRET", json.dumps(value))

    def test_tailscale_correlation_with_explicit_daemon_report_provenance(self):
        value = normalize(
            entry(
                {},
                _SYSTEMD_UNIT="tailscaled.service",
                MESSAGE='ssh-conn-20261216T101010-abc handling new SSH connection from login@example.test (100.64.0.2) to ssh-user "zeno"',
            ),
            "snowfall",
        )
        self.assertEqual(value["event"], "tailscale_ssh_session")
        self.assertEqual(value["data"]["identity_provenance"], "tailscaled_report")
        self.assertEqual(value["data"]["source_ip"], "100.64.0.2")
        unknown = normalize(
            entry(
                {},
                _SYSTEMD_UNIT="tailscaled.service",
                MESSAGE="ssh-conn-abcd unknown schema https://example.test/SECRET",
            ),
            "snowfall",
        )
        self.assertNotIn("SECRET", json.dumps(unknown))

    def test_numeric_health_survives_spool_recovery_and_old_replay(self):
        with tempfile.TemporaryDirectory() as directory:
            spool = Spool(directory, GIB, 0, "snowfall")
            value = normalize(
                entry(
                    {
                        "version": 1,
                        "event": "host_audit_status",
                        "status_complete": 1,
                        "kernel_lost": 2,
                    },
                    _SYSTEMD_UNIT="host-access-audit-status.service",
                    SYSLOG_IDENTIFIER="host-access-audit-status",
                ),
                "snowfall",
            )
            spool.append([value], "cursor")
            older = {
                **value,
                "journal_time_us": "1700000000000000",
                "data": {"kernel_lost": 0},
            }
            spool.append([older], "cursor2")
            recovered = Spool(directory, GIB, 0, "snowfall")
            self.assertEqual(recovered.metric_values()["host_status_kernel_lost"], 2)
            self.assertEqual(
                recovered.metric_values()["upstream_loss_reports_total"], 1
            )


class RetentionTests(unittest.TestCase):
    def test_both_delivery_paths_reserve_fresh_segments_from_each_tier(self):
        with tempfile.TemporaryDirectory() as directory:
            spool = Spool(directory, GIB, 0, "snowfall", local_required=True)
            for index in range(4):
                spool.append(
                    [{"source": "http", "padding": "x" * 1600}],
                    str(index),
                    now=100 + index,
                )
            archive.seal_tiers(
                spool,
                [{"source": "host_audit", "data": {"padding": "x" * 1600}}],
                "fresh",
                "snowfall",
                200,
            )
            tiers = {
                h["critical_host"]: name
                for name, h in spool.pending(limit=GIB)
                if h["sealed_at"] == 200
            }
            for batches in (
                spool.pending(limit=3500),
                list(spool.local_attempts(limit=3500)),
            ):
                self.assertTrue(
                    set(tiers.values()).issubset({name for name, _ in batches})
                )
                self.assertLessEqual(
                    sum((spool.ready / name).stat().st_size for name, _ in batches),
                    3500,
                )

    def test_ordinary_acknowledgement_does_not_hide_pending_critical_evidence(self):
        with tempfile.TemporaryDirectory() as directory:
            spool = Spool(directory, GIB, 0, "snowfall", local_required=True)
            archive.seal_tiers(
                spool, [{"source": "host_audit"}], "fresh", "snowfall", 200
            )
            batches = spool.pending()
            spool.acknowledge(
                [row for row in batches if not row[1]["critical_host"]],
                "a" * 64,
                now=200,
            )
            self.assertLess(
                spool.state().get("last_uploaded_critical", 0),
                spool.state()["last_collected_critical"],
            )
            spool.acknowledge(
                [row for row in batches if row[1]["critical_host"]], "b" * 64, now=201
            )
            self.assertEqual(
                spool.state()["last_uploaded_critical"],
                spool.state()["last_collected_critical"],
            )

    def test_crash_between_tiers_keeps_previous_cursor_and_allows_safe_replay(self):
        with tempfile.TemporaryDirectory() as directory:
            spool = Spool(directory, GIB, 0, "snowfall")
            spool.append([], "previous")
            event = normalize(entry({"version": 1, "event": "host_auth"}), "snowfall")
            append = spool.append
            calls = 0

            def interrupted(*args, **kwargs):
                nonlocal calls
                calls += 1
                if calls == 2:
                    raise OSError("synthetic interruption")
                return append(*args, **kwargs)

            with patch.object(spool, "append", side_effect=interrupted):
                with self.assertRaises(OSError):
                    archive.seal_tiers(spool, [event], "next", "snowfall", 1800000000)
            self.assertEqual(spool.state()["cursor"], "previous")
            archive.seal_tiers(spool, [event], "next", "snowfall", 1800000001)
            self.assertEqual(spool.state()["cursor"], "next")
            critical = [
                header for _, header in spool.pending() if header["critical_host"]
            ]
            self.assertEqual(len(critical), 2)

    def test_critical_two_year_and_request_one_year_boundaries(self):
        now = 1800000000

        def snapshot(age, critical=False):
            from datetime import UTC, datetime

            return {
                "id": ("a" if critical else "b") * 64,
                "hostname": "snowfall",
                "time": datetime.fromtimestamp(now - age * 86400, UTC).isoformat(),
                "tags": [
                    archive.PROFILE,
                    *([archive.CRITICAL_TAG] if critical else []),
                ],
            }

        self.assertEqual(
            archive.retention_candidates(
                [snapshot(400), snapshot(400, True)], "snowfall", now, 365, 730
            ),
            ["b" * 64],
        )
        self.assertEqual(
            archive.retention_candidates(
                [snapshot(730, True)], "snowfall", now, 365, 730
            ),
            [],
        )
        self.assertEqual(
            archive.retention_candidates(
                [snapshot(731, True)], "snowfall", now, 365, 730
            ),
            ["a" * 64],
        )

    def test_old_shorter_critical_plan_is_rejected_before_deletion(self):
        with tempfile.TemporaryDirectory() as directory:
            plan = Path(directory) / "plan"
            now = 1800000000
            plan.write_text(
                json.dumps(
                    {
                        "version": 1,
                        "repository_id": "a" * 64,
                        "generated_at": now,
                        "cutoff": now - 365 * 86400,
                        "critical_retention_days": 365,
                        "snapshot_ids": [],
                    }
                )
            )
            client = SimpleNamespace(identity=lambda: None)
            with (
                patch.object(archive, "Restic", return_value=client),
                patch.object(archive.time, "time", return_value=now),
            ):
                with self.assertRaisesRegex(ValueError, "stale"):
                    archive.admin(
                        {"repository_id": "a" * 64, "critical_retention_days": 730},
                        SimpleNamespace(
                            action="retention-apply",
                            uploads_paused=True,
                            plan=str(plan),
                        ),
                    )


if __name__ == "__main__":
    unittest.main()
