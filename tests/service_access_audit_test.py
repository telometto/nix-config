"""Request provenance, independent receipts, replay and retention acceptance."""

import contextlib
import io
import json
import sys
import tempfile
import time
import unittest
import urllib.parse
from pathlib import Path
from unittest.mock import patch
from unittest.mock import MagicMock
from types import SimpleNamespace

sys.path.insert(
    0, str(Path(__file__).resolve().parents[1] / "packages/security-log-archive")
)

import access
import archive
from model import (
    GIB,
    MAX_BATCH,
    MAX_SEGMENT,
    ArchiveError,
    ErrorReason,
    Spool,
    digest,
    encoded,
    normalize,
)


def request(cursor="one", **values):
    event = {
        "ClientHost": "198.51.100.9",
        "ClientAddr": "198.51.100.9:4321",
        "RouterName": "photos@file",
        "ServiceName": "immich@file",
        "RequestHost": "forged.example",
        "RequestMethod": "GET",
        "RequestPath": "/photo?token=SECRET#SECRET",
        "DownstreamStatus": 200,
        "entryPointName": "web",
        "StartUTC": "2026-12-11T12:00:00Z",
        "request_Cf-Access-Authenticated-User-Email": "SECRET",
        "request_X-Forwarded-For": "192.0.2.99",
        "ClientUsername": "SECRET",
        "Authorization": "SECRET",
        "Cookie": "SECRET",
        "RequestBody": "SECRET",
        **values,
    }
    return normalize(
        {
            "__CURSOR": cursor,
            "__REALTIME_TIMESTAMP": "1796990400000000",
            "_SYSTEMD_UNIT": "traefik.service",
            "MESSAGE": json.dumps(event),
        },
        "blizzard",
    )


class ProjectionTests(unittest.TestCase):
    def test_observed_peer_and_sealed_service_without_identity_claims(self):
        record = request()
        projected = access.project(record)
        self.assertNotIn("SECRET", json.dumps(projected))
        self.assertEqual(projected["event_id"], record["id"])
        self.assertEqual(projected["timestamp"], "1796990400000000")
        self.assertEqual(projected["service"], "immich@file")
        self.assertEqual(projected["source_ip"], "198.51.100.9")
        self.assertEqual(projected["source_ip_provenance"], "connection_peer")
        self.assertEqual(projected["identity"], "unknown")
        self.assertEqual(projected["authentication_result"], "unobserved")
        self.assertEqual(projected["authorization_result"], "unobserved")
        self.assertEqual(projected["path"], "/photo")
        self.assertEqual(projected["entrypoint"], "web")

    def test_missing_service_does_not_use_router_or_caller_host(self):
        for value in (None, ""):
            record = request(ServiceName=value)
            projected = access.project(record)
            self.assertEqual(projected["service"], "unmapped")
        record["data"].pop("ServiceName", None)
        self.assertEqual(access.project(record)["service"], "unmapped")

    def test_service_provider_suffix_distinguishes_services(self):
        for service in ("immich@file", "immich@docker", "api@internal"):
            self.assertEqual(
                access.project(request(ServiceName=service))["service"], service
            )

    def test_status_does_not_become_an_authentication_verdict(self):
        for status, failure in [(200, 0), (101, 0), (403, 1), (500, 1), (0, 0)]:
            with self.subTest(status=status):
                projected = access.project(request(DownstreamStatus=status))
                self.assertEqual(projected["failure"], failure)
                self.assertEqual(projected["authorization_result"], "unobserved")

    def test_invalid_peer_is_explicitly_unknown(self):
        projected = access.project(request(ClientHost="192.0.2.1, 198.51.100.1"))
        self.assertEqual(projected["source_ip"], "unknown")
        self.assertEqual(projected["source_ip_provenance"], "unavailable")

    def test_gap_and_schema_records_are_visible_without_raw_messages(self):
        record = request()
        for source, event in [("archive", "archive_gap"), ("unparsed", "unparsed")]:
            with self.subTest(source=source):
                record.update(source=source, event=event, data={"MESSAGE": "SECRET"})
                projected = access.project(record)
                self.assertEqual(projected["event"], event)
                self.assertNotIn("SECRET", json.dumps(projected))
        record.update(source="sudo", event="sudo_activity")
        self.assertIsNone(access.project(record))

    def test_invalid_timestamp_fails_without_substituting_current_time(self):
        record = request()
        record["journal_time_us"] = "invalid"
        with self.assertRaises(ValueError):
            access.project(record)


class ReceiptTests(unittest.TestCase):
    @staticmethod
    def accepted_response(port, path, body, content_type):
        if path.endswith("/query"):
            return b'{"accepted":"1"}\n'
        if path == "/internal/partition/snapshot/create":
            day = urllib.parse.parse_qs(body.decode())["partition_prefix"][0]
            return json.dumps([f"/data/partitions/{day}/snapshots/checkpoint"]).encode()
        return b""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.cfg = {
            "host": "blizzard",
            "state_dir": self.tmp.name,
            "buffer_bytes": GIB,
            "min_free_bytes": 0,
            "local_search": {
                "port": 9429,
                "router_services": {"photos@file": "immich"},
            },
        }
        self.spool = archive.spool_for(self.cfg)
        self.name = self.spool.append([request()], "one", now=100)

    def test_remote_ack_keeps_segment_until_local_ack_and_survives_restart(self):
        self.spool.acknowledge(self.spool.pending(), "a" * 64, now=110)
        reopened = archive.spool_for(self.cfg)
        self.assertTrue((reopened.ready / self.name).exists())
        self.assertEqual(reopened.pending(), [])
        self.assertEqual([n for n, _ in reopened.pending(local=True)], [self.name])
        reopened.acknowledge_local(reopened.pending(local=True), now=120)
        self.assertFalse((reopened.ready / self.name).exists())

    def test_local_ack_keeps_segment_until_remote_ack(self):
        self.spool.acknowledge_local(self.spool.pending(local=True), now=110)
        reopened = archive.spool_for(self.cfg)
        self.assertEqual(reopened.pending(local=True), [])
        self.assertTrue((reopened.ready / self.name).exists())
        reopened.acknowledge(reopened.pending(), "b" * 64, now=120)
        self.assertFalse((reopened.ready / self.name).exists())

    def test_disabling_search_discards_remote_acked_backlog_unlike_pausing(self):
        self.spool.acknowledge(self.spool.pending(), "f" * 64)
        # A paused timer does not change the two-receipt configuration.
        paused = archive.spool_for(self.cfg)
        self.assertEqual(len(paused.pending(local=True)), 1)
        self.assertTrue((paused.ready / self.name).exists())
        search = self.cfg.pop("local_search")
        archive.spool_for(self.cfg)
        self.assertFalse((paused.ready / self.name).exists())
        self.cfg["local_search"] = search
        self.assertEqual(archive.spool_for(self.cfg).pending(local=True), [])

    def test_http_success_without_readback_does_not_acknowledge(self):
        def response(port, path, body, content_type):
            return b'{"accepted":"0"}\n' if path.endswith("/query") else b""

        with (
            patch.object(access, "post", side_effect=response),
            patch.object(access.time, "sleep"),
        ):
            with self.assertRaises(ValueError):
                access.deliver(self.cfg)
        self.assertEqual(len(self.spool.pending(local=True)), 1)
        self.assertEqual(self.spool.state()["search_failures"], 1)

    def test_rejected_backlog_retains_failure_while_fresh_segments_progress(self):
        middle = self.spool.append([request("middle")], "middle", now=200)
        newest = self.spool.append([request("newest")], "newest", now=300)
        self.spool.acknowledge(self.spool.pending(), "a" * 64)
        attempts, current = [], None

        def response(port, path, body, content_type):
            nonlocal current
            if path.startswith("/insert/"):
                current = json.loads(body)["delivery_segment"]
                attempts.append(current)
                if current == middle:
                    # Preserve the failure even if the worker is stopped while
                    # processing the rest of this batch.
                    self.assertEqual(self.spool.state()["search_failures"], 1)
            if path.endswith("/query") and current == self.name:
                return b'{"accepted":"0"}\n'
            return self.accepted_response(port, path, body, content_type)

        with (
            patch.object(access, "post", side_effect=response),
            patch.object(access.time, "sleep"),
        ):
            with self.assertRaises(ArchiveError) as failed:
                access.deliver(self.cfg)
        self.assertEqual(failed.exception.reason, ErrorReason.SEARCH_READBACK_MISMATCH)
        self.assertEqual(attempts, [newest, self.name, middle])
        self.assertEqual([n for n, _ in self.spool.pending(local=True)], [self.name])
        self.assertTrue((self.spool.ready / self.name).exists())
        self.assertFalse((self.spool.ready / newest).exists())
        self.assertFalse((self.spool.ready / middle).exists())
        state = self.spool.state()
        self.assertEqual(state["search_failures"], 1)
        self.assertEqual(state["last_search_watermark"], 300)

    def test_receipt_retry_after_route_change_preserves_sealed_attribution(self):
        sent = []

        def response(port, path, body, content_type):
            if path.startswith("/insert/"):
                sent.append(json.loads(body))
            return self.accepted_response(port, path, body, content_type)

        with (
            patch.object(access, "post", side_effect=response),
            patch.object(Spool, "acknowledge_local", side_effect=OSError("crash")),
        ):
            with self.assertRaises(OSError):
                access.deliver(self.cfg)
        self.cfg["local_search"]["router_services"]["photos@file"] = "replacement"
        with patch.object(access, "post", side_effect=response):
            access.deliver(self.cfg)
        self.assertEqual(sent[0], sent[1])
        self.assertEqual(self.spool.pending(local=True), [])
        self.assertTrue((self.spool.ready / self.name).exists())

    def test_failed_checkpoint_or_cleanup_retains_remote_acknowledged_segment(self):
        self.spool.acknowledge(self.spool.pending(), "d" * 64)
        for failed_operation in ("create", "delete"):
            with self.subTest(operation=failed_operation):

                def response(port, path, body, content_type):
                    if path == "/internal/partition/snapshot/" + failed_operation:
                        raise OSError("synthetic checkpoint failure")
                    return self.accepted_response(port, path, body, content_type)

                with patch.object(access, "post", side_effect=response):
                    with self.assertRaises(OSError):
                        access.deliver(self.cfg)
                self.assertEqual(len(self.spool.pending(local=True)), 1)
                self.assertTrue((self.spool.ready / self.name).exists())
        with patch.object(access, "post", side_effect=self.accepted_response):
            access.deliver(self.cfg)
        self.assertFalse((self.spool.ready / self.name).exists())

    def test_missing_or_wrong_partition_checkpoint_does_not_acknowledge(self):
        for result in ([], {}, ["/data/partitions/20000101/snapshots/wrong-day"]):
            with self.subTest(result=result):

                def response(port, path, body, content_type):
                    if path == "/internal/partition/snapshot/create":
                        return json.dumps(result).encode()
                    return self.accepted_response(port, path, body, content_type)

                with patch.object(access, "post", side_effect=response):
                    with self.assertRaises(ValueError):
                        access.deliver(self.cfg)
                self.assertEqual(len(self.spool.pending(local=True)), 1)

    def test_backend_restart_between_readback_and_checkpoint_keeps_delivery_pending(
        self,
    ):
        self.spool.acknowledge(self.spool.pending(), "e" * 64)
        queries = 0

        def response(port, path, body, content_type):
            nonlocal queries
            if path.endswith("/query"):
                queries += 1
                # A restarted database can checkpoint its surviving partition
                # successfully while the previously visible row is now gone.
                return b'{"accepted":"1"}\n' if queries == 1 else b'{"accepted":"0"}\n'
            return self.accepted_response(port, path, body, content_type)

        with patch.object(access, "post", side_effect=response):
            with self.assertRaises(ValueError):
                access.deliver(self.cfg)
        self.assertEqual(len(self.spool.pending(local=True)), 1)
        self.assertTrue((self.spool.ready / self.name).exists())

    def test_legacy_spool_without_search_preserves_original_gc(self):
        with tempfile.TemporaryDirectory() as root:
            spool = Spool(root, GIB, 0)
            name = spool.append([request()], "one", now=100)
            spool.acknowledge(spool.pending(), "c" * 64)
            self.assertFalse((spool.ready / name).exists())


class SchedulingTests(unittest.TestCase):
    @staticmethod
    def records(sequence, large=False, expired=False):
        prefix = f"segment-{sequence:04d}-record-"
        prototype = request(
            prefix + "00000", RequestPath="/" + "p" * (4095 if large else 4)
        )
        prototype["journal_time_us"] = str(
            time.time_ns() // 1000 - int(expired) * 4 * 86400 * 1_000_000
        )
        if large:
            prototype["data"]["User-Agent"] = "a" * 1024
        count = (MAX_SEGMENT - 65536) // (len(encoded(prototype)) + 1) if large else 1
        return [
            dict(
                prototype,
                cursor=prefix + f"{index:05d}",
                id=digest(encoded(["blizzard", prefix + f"{index:05d}"])),
            )
            for index in range(count)
        ]

    def test_full_rejected_batch_rotates_during_large_and_small_arrivals(self):
        for large in (True, False):
            with self.subTest(large=large), tempfile.TemporaryDirectory() as root:
                cfg = {
                    "host": "blizzard",
                    "state_dir": root,
                    "buffer_bytes": GIB,
                    "min_free_bytes": 0,
                    "local_search": {"port": 9429},
                }
                spool = archive.spool_for(cfg)
                rejected = {
                    spool.append(
                        self.records(index, large=True, expired=True), str(index)
                    )
                    for index in range(9)
                }
                self.assertGreater(
                    sum((spool.ready / name).stat().st_size for name in rejected),
                    MAX_BATCH,
                )
                fresh, seen = {}, set()

                def run():
                    # Reopen every worker invocation: fairness must not depend
                    # on an in-memory cursor, and remote receipts stay separate.
                    current = archive.spool_for(cfg)
                    while remote := current.pending():
                        current.acknowledge(remote, "a" * 64)
                    attempts, sizes = [], []

                    def delivery(search, selected_spool, name, expected):
                        attempts.append(name)
                        sizes.append((selected_spool.ready / name).stat().st_size)
                        seen.add(name)
                        if name in rejected:
                            raise ArchiveError(ErrorReason.SEARCH_READBACK_MISMATCH)

                    with patch.object(access, "deliver_segment", side_effect=delivery):
                        with self.assertRaises(ArchiveError) as failed:
                            access.deliver(cfg, current)
                    self.assertEqual(
                        failed.exception.reason, ErrorReason.SEARCH_READBACK_MISMATCH
                    )
                    self.assertLessEqual(sum(sizes), MAX_BATCH)
                    self.assertEqual(len(attempts), len(set(attempts)))
                    self.assertEqual(attempts[0], max(current_pending))
                    self.assertEqual(current.pending(), [])
                    return {n for n, _ in current.pending(limit=GIB, local=True)}

                for cycle in range(6):
                    for index in range(2):
                        sequence = 9 + 2 * cycle + index
                        name = spool.append(
                            self.records(sequence, large=large), str(sequence)
                        )
                        fresh[name] = cycle
                    current_pending = {
                        n for n, _ in spool.pending(limit=GIB, local=True)
                    }
                    pending = run()
                    self.assertTrue(rejected.issubset(pending))
                    self.assertFalse(
                        {name for name, born in fresh.items() if born <= cycle - 2}
                        & pending
                    )
                # Stopping arrivals must also drain all remaining eligible data.
                for _ in range(4):
                    current_pending = {
                        n for n, _ in spool.pending(limit=GIB, local=True)
                    }
                    pending = run()
                self.assertEqual(pending, rejected)
                self.assertTrue(rejected.issubset(seen))
                self.assertTrue(
                    all((spool.ready / name).is_file() for name in rejected)
                )

    def test_interrupted_attempt_advances_cursor_without_a_delivery_receipt(self):
        with tempfile.TemporaryDirectory() as root:
            spool = Spool(root, GIB, 0, local_required=True)
            names = [
                spool.append(self.records(index), str(index)) for index in range(4)
            ]
            spool.acknowledge(spool.pending(), "b" * 64)
            attempts = spool.local_attempts()
            self.assertEqual(next(attempts)[0], names[-1])
            self.assertEqual(spool.state().get("search_cursor", ""), "")
            self.assertEqual(next(attempts)[0], names[0])
            attempts.close()  # Worker stops before validation or acknowledgement.
            reopened = Spool(root, GIB, 0, local_required=True)
            self.assertEqual(reopened.state()["search_cursor"], names[0])
            retry = reopened.local_attempts()
            self.assertEqual(next(retry)[0], names[-1])
            self.assertEqual(next(retry)[0], names[1])
            self.assertEqual([n for n, _ in reopened.pending(local=True)], names)
            retry.close()

    def test_cycle_boundary_prevents_arrivals_from_deferring_old_retries(self):
        with tempfile.TemporaryDirectory() as root:
            spool = Spool(root, GIB, 0, local_required=True)
            names = [
                spool.append(self.records(index), str(index)) for index in range(4)
            ]
            backlog_turns = []
            for cycle in range(12):
                spool = Spool(root, GIB, 0, local_required=True)
                for index in range(2):
                    sequence = 4 + cycle * 2 + index
                    names.append(spool.append(self.records(sequence), str(sequence)))
                spool.acknowledge(spool.pending(), "c" * 64)
                # Enough room for the newest seal plus one backlog attempt.
                limit = 2 * max((spool.ready / name).stat().st_size for name in names)
                selected = list(spool.local_attempts(limit=limit))
                self.assertEqual(len(selected), 2)
                self.assertEqual(selected[0][0], names[-1])
                backlog_turns.append(selected[1][0])
            self.assertGreaterEqual(backlog_turns.count(names[0]), 2)
            self.assertEqual({n for n, _ in spool.pending(local=True)}, set(names))

    def test_large_candidate_gets_next_turn_after_partial_batch(self):
        with tempfile.TemporaryDirectory() as root:
            spool = Spool(root, GIB, 0, local_required=True)
            records = [
                request("first"),
                request("large", RequestPath="/" + "p" * 4095),
                request("after"),
                request("latest"),
            ]
            names = [spool.append([record], record["cursor"]) for record in records]
            limit = sum((spool.ready / names[index]).stat().st_size for index in (1, 3))
            first = list(spool.local_attempts(limit=limit))
            self.assertEqual([n for n, _ in first], [names[3], names[0]])
            second = list(spool.local_attempts(limit=limit))
            self.assertEqual([n for n, _ in second], [names[3], names[1]])
            self.assertEqual([n for n, _ in spool.pending(local=True)], names)


class RetentionTests(unittest.TestCase):
    def test_configured_window_preserves_every_snapshot(self):
        from datetime import UTC, datetime

        now = 2_000_000_000
        snapshot = {
            "hostname": "blizzard",
            "tags": [archive.PROFILE],
            "id": "a" * 64,
            "time": datetime.fromtimestamp(now - 400 * 86400, UTC).isoformat(),
        }
        self.assertEqual(
            archive.retention_candidates([snapshot], "blizzard", now, days=730), []
        )
        self.assertEqual(
            archive.retention_candidates([snapshot], "blizzard", now, days=365),
            ["a" * 64],
        )

    def test_increased_retention_rejects_an_older_shorter_plan(self):
        now = 2_000_000_000
        with tempfile.TemporaryDirectory() as root:
            plan = Path(root) / "plan.json"
            plan.write_text(
                json.dumps(
                    {
                        "version": 1,
                        "repository_id": "a" * 64,
                        "generated_at": now - 10,
                        "cutoff": now - 365 * 86400,
                        "snapshot_ids": ["b" * 64],
                    }
                )
            )
            client = MagicMock()
            cfg = {"repository_id": "a" * 64, "host": "blizzard", "retention_days": 730}
            args = SimpleNamespace(
                action="retention-apply", uploads_paused=True, plan=str(plan)
            )
            with (
                patch.object(archive, "Restic", return_value=client),
                patch.object(archive.time, "time", return_value=now),
            ):
                with self.assertRaisesRegex(ValueError, "retention preview is stale"):
                    archive.admin(cfg, args)
            client.run.assert_not_called()


class DiagnosticTests(unittest.TestCase):
    def test_search_failures_have_distinct_redacted_cli_reasons(self):
        for reason in (
            "search_timestamp_invalid",
            "search_readback_mismatch",
            "search_checkpoint_invalid",
        ):
            with self.subTest(reason=reason), tempfile.TemporaryDirectory() as root:
                cfg = {
                    "host": "blizzard",
                    "state_dir": root,
                    "buffer_bytes": GIB,
                    "min_free_bytes": 0,
                    "local_search": {"port": 9429},
                }
                record = request()
                if reason == "search_timestamp_invalid":
                    record["journal_time_us"] = "PRIVATE_PAYLOAD"
                spool = archive.spool_for(cfg)
                spool.append([record], "one")
                config_file = Path(root) / "PRIVATE_CONFIG.json"
                config_file.write_text(json.dumps(cfg))
                stderr = io.StringIO()

                def response(port, path, body, content_type):
                    if path.endswith("/query"):
                        return (
                            b'{"accepted":"0"}\n'
                            if reason == "search_readback_mismatch"
                            else b'{"accepted":"1"}\n'
                        )
                    if path.endswith("/create"):
                        return b'["/PRIVATE_PAYLOAD/partitions/20000101/snapshots/invalid"]'
                    return b""

                with (
                    patch.object(
                        sys,
                        "argv",
                        ["archive.py", "--config", str(config_file), "search"],
                    ),
                    patch.object(access, "post", side_effect=response),
                    patch.object(access.time, "sleep"),
                    contextlib.redirect_stderr(stderr),
                ):
                    self.assertEqual(archive.main(), 1)
                self.assertIn(f"phase=search reason={reason};", stderr.getvalue())
                self.assertNotIn("PRIVATE", stderr.getvalue())
                self.assertEqual(len(spool.pending(local=True)), 1)
                self.assertEqual(spool.state()["search_failures"], 1)

    def test_export_target_and_paging_failures_have_redacted_cli_reasons(self):
        for reason in ("export_target_exists", "export_response_invalid"):
            with self.subTest(reason=reason), tempfile.TemporaryDirectory() as root:
                config_file = Path(root) / "PRIVATE_CONFIG.json"
                config_file.write_text(json.dumps({"local_search": {"port": 9429}}))
                target = Path(root) / "PRIVATE_TARGET.jsonl"
                if reason == "export_target_exists":
                    target.write_text("existing data")
                stderr = io.StringIO()

                def response(port, path, body, content_type, **kwargs):
                    if b"count_uniq" in body:
                        return b'{"records":"1"}\n'
                    return b'{"event_id":"PRIVATE_PAYLOAD"}\n'

                with (
                    patch.object(
                        sys,
                        "argv",
                        [
                            "archive.py",
                            "--config",
                            str(config_file),
                            "search-export",
                            "--since",
                            "2026-12-10T00:00:00Z",
                            "--until",
                            "2026-12-12T00:00:00Z",
                            "--target",
                            str(target),
                        ],
                    ),
                    patch.object(access, "post", side_effect=response),
                    contextlib.redirect_stderr(stderr),
                ):
                    self.assertEqual(archive.main(), 1)
                self.assertIn(
                    f"phase=search-export reason={reason};", stderr.getvalue()
                )
                self.assertNotIn("PRIVATE", stderr.getvalue())
                if reason == "export_target_exists":
                    self.assertEqual(target.read_text(), "existing data")
                else:
                    self.assertFalse(target.exists())


if __name__ == "__main__":
    unittest.main()
