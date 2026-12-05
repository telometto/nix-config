"""Public synthetic audit records only; never opens the running host's audit data."""

import importlib.util
import io
import json
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).absolute().parents[1]
SPEC = importlib.util.spec_from_file_location(
    "execution_audit", ROOT / "packages/execution-audit/audit.py"
)
audit = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(audit)
sys.path.insert(0, str(ROOT / "packages/security-log-archive"))
model = __import__("model")

SYSCALL = (
    b"type=SYSCALL msg=audit(1796400000.123:42): arch=c000003e syscall=59 "
    b"success=yes exit=0 a0=SECRET a1=SECRET a2=SECRET a3=SECRET "
    b"ppid=1 pid=123 auid=4294967295 uid=997 euid=997 ses=4294967295 "
    b'comm="SECRET" exe="/nix/store/public-tool/bin/tool" key="nixconfig_exec"\n'
)


def stream(data):
    output = io.StringIO()
    audit.filter_stream(io.BytesIO(data), output, "nixconfig_exec")
    return [json.loads(line) for line in output.getvalue().splitlines()]


class ExecutionTests(unittest.TestCase):
    def test_service_exec_keeps_identity_without_command_arguments(self):
        records = stream(SYSCALL)
        self.assertEqual(len(records), 1)
        self.assertEqual(records[0]["auid"], 4294967295)
        self.assertEqual(records[0]["exe"], "/nix/store/public-tool/bin/tool")
        self.assertEqual(records[0]["serial"], 42)
        self.assertNotIn("SECRET", json.dumps(records))

    def test_other_keys_and_argument_records_are_discarded(self):
        self.assertEqual(
            stream(
                SYSCALL.replace(b"nixconfig_exec", b"other_key")
                + b'type=EXECVE msg=audit(1796400000.123:42): a0="SECRET"\n'
                + b"type=PROCTITLE msg=audit(1796400000.123:42): proctitle=SECRET\n"
            ),
            [],
        )

    def test_native_enriched_protocol_preserves_reserved_key(self):
        enriched = SYSCALL.rstrip(b"\n") + (
            b'\x1dARCH=x86_64 SYSCALL=execve AUID="unset" UID="SECRET"\n'
        )
        self.assertEqual(stream(enriched), stream(SYSCALL))
        self.assertNotIn("SECRET", json.dumps(stream(enriched)))

    def test_native_subject_annotations_do_not_drop_execution(self):
        data = SYSCALL.replace(b"key=", b"subj=public-profile (enforce) key=")
        self.assertEqual(stream(data), stream(SYSCALL))

    def test_failed_exec_and_hex_executable(self):
        record = stream(
            SYSCALL.replace(b"success=yes exit=0", b"success=no exit=-13").replace(
                b'"/nix/store/public-tool/bin/tool"', b"2F62696E2F746F6F6C"
            )
        )[0]
        self.assertEqual(record["success"], "no")
        self.assertEqual(record["exit"], -13)
        self.assertEqual(record["exe"], "/bin/tool")

    def test_native_quoted_values_preserve_literal_bytes(self):
        original_exe = b"/nix/store/public-tool/bin/tool"
        for name in (b"public\\tool", b"public\\\\tool", b"public\\", b"public'tool"):
            for field, original in ((b"comm", b"SECRET"), (b"exe", original_exe)):
                value = name if field == b"comm" else b"/tmp/" + name
                data = SYSCALL.replace(
                    field + b'="' + original + b'"', field + b'="' + value + b'"'
                )
                expected_exe = original_exe if field == b"comm" else value
                for suffix in (b"", b'\x1dUID="SECRET" exe="/untrusted"'):
                    with self.subTest(field=field, name=name, suffix=suffix):
                        records = stream(data.rstrip(b"\n") + suffix + b"\n")
                        self.assertEqual([r["event"] for r in records], ["execution"])
                        self.assertEqual(records[0]["exe"], expected_exe.decode())
                        self.assertNotIn("SECRET", json.dumps(records))

    def test_hex_executable_preserves_native_string_bytes(self):
        for exe in (
            b"/tmp/public\\\\tool",
            b"/tmp/public\\",
            b"/tmp/public tool",
            b'/tmp/public"tool',
            "/tmp/public-ø".encode(),
        ):
            with self.subTest(exe=exe):
                records = stream(
                    SYSCALL.replace(
                        b'"/nix/store/public-tool/bin/tool"', exe.hex().upper().encode()
                    )
                )
                self.assertEqual(records[0]["event"], "execution")
                self.assertEqual(records[0]["exe"], exe.decode())
                self.assertNotIn("SECRET", json.dumps(records))

    def test_unusual_executable_bytes_keep_identity_through_archive(self):
        for exe in (b"/tmp/public-\xff", b"/tmp/public-\n", b"/tmp/public-\t"):
            data = SYSCALL.replace(
                b'"/nix/store/public-tool/bin/tool"', exe.hex().upper().encode()
            )
            for suffix in (b"", b'\x1dUID="SECRET" exe="/untrusted"'):
                with self.subTest(exe=exe, suffix=suffix):
                    events = stream(data.rstrip(b"\n") + suffix + b"\n")
                    self.assertEqual([e["event"] for e in events], ["execution"])
                    event = events[0]
                    self.assertEqual(
                        (event["pid"], event["uid"], event["serial"]), (123, 997, 42)
                    )
                    self.assertNotIn("exe", event)
                    self.assertEqual(bytes.fromhex(event["exe_hex"]), exe)
                    entry = {
                        "__CURSOR": "synthetic-unusual-path",
                        "_SYSTEMD_UNIT": "auditd.service",
                        "SYSLOG_IDENTIFIER": "execution-audit",
                        "MESSAGE": json.dumps(event | {"argv": "SECRET"}),
                    }
                    archived = model.normalize(entry, "fixture")
                    serialized = model.encoded(archived)
                    restored = json.loads(serialized)["data"]
                    self.assertEqual(bytes.fromhex(restored["exe_hex"]), exe)
                    self.assertEqual(
                        (restored["pid"], restored["uid"], restored["serial"]),
                        (123, 997, 42),
                    )
                    self.assertTrue(serialized.isascii())
                    self.assertNotIn(b"SECRET", serialized)

    def test_archive_keeps_long_hex_path_without_truncation(self):
        exe = b"/" + b"dir/" * 1000 + b"public-\xff"
        self.assertLess(len(exe), 4096)
        self.assertGreater(len(exe.hex()), 4096)
        event = stream(
            SYSCALL.replace(b'"/nix/store/public-tool/bin/tool"', exe.hex().encode())
        )[0]
        self.assertEqual(event["event"], "execution")
        archived = model.normalize(
            {
                "__CURSOR": "synthetic-long-path",
                "_SYSTEMD_UNIT": "auditd.service",
                "SYSLOG_IDENTIFIER": "execution-audit",
                "MESSAGE": json.dumps(event),
            },
            "fixture",
        )
        self.assertEqual(bytes.fromhex(archived["data"]["exe_hex"]), exe)
        self.assertNotIn("exe_hex", archived.get("truncated", []))

    def test_invalid_executable_path_bytes_drop_and_resume(self):
        for exe in (b"relative", b"/tmp/public-\0", b"/" + b"x" * 4096):
            with self.subTest(exe=exe[:32]):
                records = stream(
                    SYSCALL.replace(
                        b'"/nix/store/public-tool/bin/tool"', exe.hex().encode()
                    )
                    + SYSCALL
                )
                self.assertEqual(
                    [r["event"] for r in records], ["execution_audit_drop", "execution"]
                )
                self.assertEqual(records[0]["reason"], "malformed_record")
                self.assertNotIn("SECRET", json.dumps(records))

    def test_malformed_native_quotes_drop_without_input_and_resume(self):
        for original, malformed in (
            (b'comm="SECRET"', b'comm="SECRET'),
            (b'"/nix/store/public-tool/bin/tool"', b'"/tmp/SECRET'),
            (b'"/nix/store/public-tool/bin/tool"', b'"/tmp/SECRET"suffix'),
        ):
            with self.subTest(malformed=malformed):
                records = stream(SYSCALL.replace(original, malformed) + SYSCALL)
                self.assertEqual(
                    [r["event"] for r in records], ["execution_audit_drop", "execution"]
                )
                self.assertEqual(records[0]["reason"], "malformed_record")
                self.assertNotIn("SECRET", json.dumps(records))

    def test_bad_records_never_echo_input_and_resume_after_oversize(self):
        records = stream(
            b"SECRET" * audit.MAX_LINE
            + b"\n"
            + SYSCALL.replace(b"pid=123", b"pid=SECRET")
            + SYSCALL.replace(b"exe=", b"exe=\xff")
            + SYSCALL
        )
        self.assertEqual(
            [r["event"] for r in records], ["execution_audit_drop"] * 3 + ["execution"]
        )
        self.assertEqual(records[2]["dropped_total"], 3)
        self.assertNotIn("SECRET", json.dumps(records))

    def test_status_is_allowlisted_and_incomplete_is_visible(self):
        kernel = "enabled 1\npid 42\nlost 3\nbacklog 4\nbacklog_limit 8192\nrate_limit 0\nSECRET token\n"
        state = (
            "current plugin queue depth = 2\nmax plugin queue depth used = 125\nplugin queue size = 2000\n"
            "plugin queue overflow detected = yes\nplugin queueing suspended = no\n"
            "Number of active plugins = 1\nSECRET = token\n"
        )
        result = audit.status_record(kernel, state, fresh=True)
        self.assertEqual(result["kernel_lost"], 3)
        self.assertEqual(result["dispatcher_overflow"], 1)
        self.assertEqual(result["dispatcher_peak"], 125)
        self.assertEqual(result["status_complete"], 1)
        self.assertNotIn("SECRET", json.dumps(result))
        self.assertEqual(
            audit.status_record(kernel, state, fresh=False)["status_complete"], 0
        )
        self.assertEqual(
            audit.status_record("SECRET", "SECRET", fresh=True)["status_complete"], 0
        )

    def test_status_reader_rejects_stale_or_nonregular_state(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "state"
            path.write_text("plugin queue size = 2000\n")
            self.assertEqual(
                audit.read_state(path, now=path.stat().st_mtime + 181), ("", False)
            )
            link = Path(directory) / "link"
            link.symlink_to(path)
            self.assertEqual(audit.read_state(link), ("", False))

    def test_archive_second_allowlist_and_trusted_unit(self):
        event = stream(SYSCALL)[0] | {"argv": "SECRET", "raw": "SECRET"}
        entry = {
            "__CURSOR": "synthetic-1",
            "_SYSTEMD_UNIT": "auditd.service",
            "SYSLOG_IDENTIFIER": "execution-audit",
            "MESSAGE": json.dumps(event),
        }
        record = model.normalize(entry, "fixture")
        self.assertEqual(record["source"], "execution_audit")
        self.assertEqual(record["data"]["pid"], 123)
        self.assertNotIn("SECRET", json.dumps(record))
        entry["_SYSTEMD_UNIT"] = "untrusted.service"
        self.assertIsNone(model.normalize(entry, "fixture"))


if __name__ == "__main__":
    unittest.main()
