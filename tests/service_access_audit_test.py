"""Request provenance, independent receipts, replay and retention acceptance."""

import json
import sys
import tempfile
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
from model import GIB, Spool, normalize


def request(cursor="one", **values):
    event = {
        "ClientHost": "198.51.100.9",
        "ClientAddr": "198.51.100.9:4321",
        "RouterName": "photos@file",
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
    def test_observed_peer_and_configured_service_without_identity_claims(self):
        record = request()
        projected = access.project(record, {"photos@file": "immich"})
        self.assertNotIn("SECRET", json.dumps(projected))
        self.assertEqual(projected["event_id"], record["id"])
        self.assertEqual(projected["timestamp"], "1796990400000000")
        self.assertEqual(projected["service"], "immich")
        self.assertEqual(projected["source_ip"], "198.51.100.9")
        self.assertEqual(projected["source_ip_provenance"], "connection_peer")
        self.assertEqual(projected["identity"], "unknown")
        self.assertEqual(projected["authentication_result"], "unobserved")
        self.assertEqual(projected["authorization_result"], "unobserved")
        self.assertEqual(projected["path"], "/photo")
        self.assertEqual(projected["entrypoint"], "web")

    def test_unknown_router_does_not_use_caller_host_as_service(self):
        projected = access.project(request(RouterName="unknown@file"), {})
        self.assertEqual(projected["service"], "unmapped")

    def test_status_does_not_become_an_authentication_verdict(self):
        for status, failure in [(200, 0), (101, 0), (403, 1), (500, 1), (0, 0)]:
            with self.subTest(status=status):
                projected = access.project(request(DownstreamStatus=status), {})
                self.assertEqual(projected["failure"], failure)
                self.assertEqual(projected["authorization_result"], "unobserved")

    def test_invalid_peer_is_explicitly_unknown(self):
        projected = access.project(request(ClientHost="192.0.2.1, 198.51.100.1"), {})
        self.assertEqual(projected["source_ip"], "unknown")
        self.assertEqual(projected["source_ip_provenance"], "unavailable")

    def test_gap_and_schema_records_are_visible_without_raw_messages(self):
        record = request()
        for source, event in [("archive", "archive_gap"), ("unparsed", "unparsed")]:
            with self.subTest(source=source):
                record.update(source=source, event=event, data={"MESSAGE": "SECRET"})
                projected = access.project(record, {})
                self.assertEqual(projected["event"], event)
                self.assertNotIn("SECRET", json.dumps(projected))
        record.update(source="sudo", event="sudo_activity")
        self.assertIsNone(access.project(record, {}))

    def test_invalid_timestamp_fails_without_substituting_current_time(self):
        record = request()
        record["journal_time_us"] = "invalid"
        with self.assertRaises(ValueError):
            access.project(record, {})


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

    def test_partial_delivery_retries_with_same_event_id(self):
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


if __name__ == "__main__":
    unittest.main()
