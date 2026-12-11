"""Real VictoriaLogs ingestion, replay, grouping, detail and paged export."""

import argparse
import json
import socket
import subprocess
import tempfile
import time
import urllib.parse
from datetime import UTC, datetime, timedelta
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

from service_access_audit_test import access, archive, request


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--victorialogs", required=True)
    args = parser.parse_args()
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    with tempfile.TemporaryDirectory(prefix="access-runtime-") as scratch:
        root = Path(scratch)
        with (root / "server.log").open("w") as log:
            process = None

            def start():
                nonlocal process
                process = subprocess.Popen(
                    [
                        args.victorialogs,
                        f"-httpListenAddr=127.0.0.1:{port}",
                        f"-storageDataPath={root}/logs",
                        "-storage.minFreeDiskSpaceBytes=1MiB",
                        "-retentionPeriod=365d",
                        "-retention.maxDiskSpaceUsageBytes=1GiB",
                        # Keep new parts volatile unless delivery explicitly
                        # checkpoints them; elapsed wall time cannot pass the test.
                        "-inmemoryDataFlushInterval=1h",
                    ],
                    stdout=log,
                    stderr=subprocess.STDOUT,
                )
                for _ in range(100):
                    if process.poll() is not None:
                        raise AssertionError((root / "server.log").read_text())
                    try:
                        query("*")
                        return
                    except OSError:
                        time.sleep(0.05)
                raise AssertionError("VictoriaLogs did not start")

            try:

                def query(expr):
                    body = urllib.parse.urlencode({"query": expr}).encode()
                    raw = access.post(
                        port,
                        "/select/logsql/query",
                        body,
                        "application/x-www-form-urlencoded",
                    )
                    return [json.loads(line) for line in raw.splitlines()]

                start()
                cfg = {
                    "host": "blizzard",
                    "state_dir": str(root / "spool"),
                    "buffer_bytes": 1024**3,
                    "min_free_bytes": 0,
                    "local_search": {
                        "port": port,
                        "router_services": {
                            "photos@file": "immich",
                            "metrics@file": "grafana",
                        },
                    },
                }
                base = (datetime.now(UTC) - timedelta(days=2)).replace(
                    hour=12, minute=0, second=0, microsecond=0
                )
                records = []
                for index, values in enumerate(
                    [
                        {},
                        {"DownstreamStatus": 403},
                        {
                            "DownstreamStatus": 500,
                            "RouterName": "metrics@file",
                            "ServiceName": "grafana@file",
                        },
                        {"ClientHost": "198.51.100.90"},
                        {},
                    ]
                ):
                    record = request(f"fixture-{index}", **values)
                    # Natural hex-ID order (2, 10, a) differs from lexical
                    # keyset bounds (10, 2, a); these must page consistently.
                    if index < 3:
                        record["id"] = ["2" + "a" * 63, "10" + "a" * 62, "a" * 64][
                            index
                        ]
                    when = base + timedelta(seconds=index * 10, days=int(index == 4))
                    if index == 1:
                        when = base + timedelta(microseconds=1)
                    record["journal_time_us"] = str(int(when.timestamp() * 1e6))
                    records.append(record)
                spool = archive.spool_for(cfg)
                statuses = []
                for index, (source, event) in enumerate(
                    [
                        ("unparsed", "unparsed"),
                        ("archive", "archive_gap"),
                        ("archive", "archive_watermark"),
                    ]
                ):
                    record = request(f"status-{index}")
                    record.update(source=source, event=event, data={})
                    record["journal_time_us"] = str(
                        int((base + timedelta(days=1, seconds=index)).timestamp() * 1e6)
                    )
                    statuses.append(record)
                spool.append([*records, *statuses], "fixture-4")
                # Backlog keeps the service sealed at collection, even when
                # configuration changes before delivery or a receipt retry.
                cfg["local_search"]["router_services"]["photos@file"] = (
                    "backlog-replacement"
                )
                with patch.object(
                    type(spool),
                    "acknowledge_local",
                    side_effect=OSError("crash before receipt"),
                ):
                    try:
                        access.deliver(cfg)
                    except OSError:
                        pass
                    else:
                        raise AssertionError("receipt failure was not injected")
                cfg["local_search"]["router_services"]["photos@file"] = (
                    "retry-replacement"
                )
                access.deliver(cfg)
                # Replay the same journal event in another sealed segment.
                spool.append([records[0]], "replayed-cursor")
                access.deliver(cfg)
                # Identical receipt retries may also be deduplicated during
                # storage merges; correctness depends on distinct request IDs.
                assert (
                    int(
                        query('source:="traefik" | stats count_uniq(event_id) as n')[0][
                            "n"
                        ]
                    )
                    == 5
                )
                dashboard = json.loads(
                    (
                        Path(__file__).resolve().parents[1]
                        / "dashboards/host/blizzard/service-access-audit.json"
                    ).read_text()
                )

                def expression(panel_id, **selection):
                    expr = next(p for p in dashboard["panels"] if p["id"] == panel_id)[
                        "targets"
                    ][0]["expr"]
                    for name in ("service", "identity", "source_ip"):
                        expr = expr.replace(
                            "${" + name + ":doublequote}",
                            json.dumps(selection.get(name, "")),
                        )
                    return expr

                summaries = query(expression(2))
                assert len(summaries) == 4, summaries
                assert sum(int(row["requests"]) for row in summaries) == 5, summaries
                assert sum(int(row["failures"]) for row in summaries) == 2, summaries
                group = next(
                    row
                    for row in summaries
                    if row["service"] == "immich@file" and row["requests"] == "2"
                )
                assert (
                    datetime.fromisoformat(group["first_seen"].replace("Z", "+00:00"))
                    == base
                ), group
                assert datetime.fromisoformat(
                    group["last_seen"].replace("Z", "+00:00")
                ) == base + timedelta(microseconds=1), group
                details = query(expression(3))
                assert [row["event_id"] for row in details] == [
                    r["id"] for r in records
                ], details
                assert all(
                    row["identity"] == "unknown"
                    and row["authorization_result"] == "unobserved"
                    for row in details
                )
                assert "SECRET" not in json.dumps(details)
                exact_group = query(
                    expression(
                        3,
                        service="immich@file",
                        identity="unknown",
                        source_ip="198.51.100.9",
                    )
                )
                assert [row["event_id"] for row in exact_group] == [
                    records[index]["id"] for index in (0, 1, 4)
                ], exact_group
                assert query(expression(3, service="imm")) == []
                assert query(expression(3, service="backlog-replacement")) == []
                assert query(expression(3, service="retry-replacement")) == []
                assert query(expression(3, identity='unknown".')) == []
                collection = query(expression(4))
                assert [row["event_id"] for row in collection] == [
                    r["id"] for r in reversed(statuses)
                ], collection
                export = root / "requests.jsonl"
                access.export(
                    cfg,
                    SimpleNamespace(
                        since=(base - timedelta(days=1)).isoformat(),
                        until=(base + timedelta(days=2)).isoformat(),
                        page_size=2,
                        target=str(export),
                    ),
                )
                exported = [
                    json.loads(line) for line in export.read_text().splitlines()
                ]
                assert [row["event_id"] for row in exported] == [
                    r["id"] for r in records
                ], exported
                assert export.stat().st_mode & 0o777 == 0o600
                # Both receipt paths must finish before shared segment removal.
                assert spool.pending(local=True) == []
                assert len(spool.pending()) == 2
                spool.acknowledge(spool.pending(), "a" * 64)
                assert not list(spool.ready.iterdir())

                def append_current(cursor):
                    record = request(cursor)
                    record["journal_time_us"] = str(time.time_ns() // 1000)
                    spool.append([record], cursor)
                    return record

                def by_id(record):
                    return query(
                        '_stream:{host="blizzard",source="traefik",service="immich@file"} '
                        + f"event_id:={json.dumps(record['id'])}"
                    )

                # No spool payload remains available to hide a false receipt
                # by replaying it after a restart. Both receipts must be safe.
                acknowledged = append_current("crash-after-both-receipts")
                access.deliver(cfg)
                spool.acknowledge(spool.pending(), "b" * 64)
                assert not list(spool.ready.iterdir())
                process.kill()
                process.wait(timeout=10)
                start()
                assert len(by_id(acknowledged)) == 1, (
                    "acknowledged request lost on SIGKILL"
                )
                assert (
                    int(
                        query('source:="traefik" | stats count_uniq(event_id) as n')[0][
                            "n"
                        ]
                    )
                    == 6
                )
                access.deliver(cfg)
                assert len(by_id(acknowledged)) == 1

                # If the backend crashes after read-back but before its disk
                # checkpoint, the local receipt must remain pending for replay.
                interrupted = append_current("crash-before-checkpoint")
                spool.acknowledge(spool.pending(), "c" * 64)
                original_post = access.post

                def crash_before_checkpoint(port, path, body, content_type):
                    if path == "/internal/partition/snapshot/create":
                        process.kill()
                        process.wait(timeout=10)
                        raise OSError("synthetic backend crash before checkpoint")
                    return original_post(port, path, body, content_type)

                with patch.object(access, "post", side_effect=crash_before_checkpoint):
                    try:
                        access.deliver(cfg)
                    except OSError:
                        pass
                    else:
                        raise AssertionError(
                            "delivery acknowledged without a disk checkpoint"
                        )
                assert len(spool.pending(local=True)) == 1
                assert list(spool.ready.iterdir())
                start()
                assert by_id(interrupted) == []
                access.deliver(cfg)
                assert not list(spool.ready.iterdir())
                process.kill()
                process.wait(timeout=10)
                start()
                assert len(by_id(interrupted)) == 1, "replayed request was not durable"

                # A transparent restart can return a successful snapshot for
                # the existing day while omitting this new, formerly visible row.
                restarted = append_current("restart-between-readback-and-checkpoint")
                spool.acknowledge(spool.pending(), "d" * 64)
                restart_once = False

                def restart_before_checkpoint(port, path, body, content_type):
                    nonlocal restart_once
                    if (
                        path == "/internal/partition/snapshot/create"
                        and not restart_once
                    ):
                        restart_once = True
                        process.kill()
                        process.wait(timeout=10)
                        start()
                    return original_post(port, path, body, content_type)

                with patch.object(
                    access, "post", side_effect=restart_before_checkpoint
                ):
                    try:
                        access.deliver(cfg)
                    except ValueError:
                        pass
                    else:
                        raise AssertionError(
                            "checkpoint acknowledged rows lost before restart"
                        )
                assert restart_once
                assert len(spool.pending(local=True)) == 1
                assert by_id(restarted) == []
                access.deliver(cfg)
                assert not list(spool.ready.iterdir())
                process.kill()
                process.wait(timeout=10)
                start()
                assert len(by_id(restarted)) == 1
                snapshots = json.loads(
                    access.post(
                        port,
                        "/internal/partition/snapshot/list",
                        b"",
                        "application/x-www-form-urlencoded",
                    )
                )
                assert snapshots == [], snapshots
                print(
                    "VictoriaLogs replay, summaries, export and SIGKILL durability before/after receipt passed"
                )
            except Exception:
                print((root / "server.log").read_text())
                raise
            finally:
                if process is not None and process.poll() is None:
                    process.terminate()
                    process.wait(timeout=10)


if __name__ == "__main__":
    main()
