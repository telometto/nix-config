"""Real local search/checkpoint/export and restic recovery for host evidence."""

import argparse
import io
import json
import socket
import subprocess
import sys
import tempfile
import time
import urllib.parse
from datetime import UTC, datetime, timedelta
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).absolute().parent))
from host_access_audit_test import access, archive, entry, normalize  # noqa: E402


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--victorialogs", required=True)
    args = parser.parse_args()
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    with tempfile.TemporaryDirectory(prefix="host-audit-runtime-") as scratch:
        root = Path(scratch)
        password = root / "password"
        password.write_text("public-disposable-fixture-password")
        cfg = {
            "host": "snowfall",
            "state_dir": str(root / "spool"),
            "staging_dir": str(root / "staging"),
            "buffer_bytes": 1024**3,
            "min_free_bytes": 0,
            "retention_days": 365,
            "critical_retention_days": 730,
            "repository": str(root / "repository"),
            "admin_repository": str(root / "repository"),
            "credentials": {"password": str(password)},
            "local_search": {"port": port, "host_security": True},
        }
        client = archive.Restic(cfg)
        client.run("init")
        cfg["repository_id"] = client.run("cat", "config", json_result=True)["id"]
        log = (root / "server.log").open("w")
        process = None

        def query(expr):
            body = urllib.parse.urlencode({"query": expr}).encode()
            return [
                json.loads(line)
                for line in access.post(
                    port,
                    "/select/logsql/query",
                    body,
                    "application/x-www-form-urlencoded",
                ).splitlines()
            ]

        def start():
            nonlocal process
            process = subprocess.Popen(
                [
                    args.victorialogs,
                    f"-httpListenAddr=127.0.0.1:{port}",
                    f"-storageDataPath={root / 'logs'}",
                    "-storage.minFreeDiskSpaceBytes=1MiB",
                    "-retentionPeriod=365d",
                    "-inmemoryDataFlushInterval=1h",
                ],
                stdout=log,
                stderr=subprocess.STDOUT,
            )
            for _ in range(100):
                if process.poll() is not None:
                    raise AssertionError("disposable VictoriaLogs failed")
                try:
                    query("*")
                    return
                except OSError:
                    time.sleep(0.05)
            raise AssertionError("disposable VictoriaLogs did not start")

        try:
            start()
            now = time.time()
            records = []
            for index, event in enumerate(
                (
                    {
                        "event": "host_auth",
                        "acct": "fixture",
                        "auid": 1000,
                        "uid": 0,
                        "result": "success",
                    },
                    {
                        "event": "host_auth",
                        "acct": "fixture",
                        "auid": 1000,
                        "uid": 0,
                        "result": "failed",
                    },
                    {
                        "event": "host_file_change",
                        "target": "authorized_keys",
                        "operation": "open_truncate",
                        "auid": 1000,
                        "euid": 0,
                    },
                )
            ):
                record = normalize(
                    entry(
                        {"version": 1, **event, "cmd": "SECRET"},
                        __CURSOR=f"fixture-{index}",
                        __REALTIME_TIMESTAMP=str(int((now - 10 + index) * 1e6)),
                    ),
                    cfg["host"],
                )
                records.append(record)
            http = normalize(
                entry(
                    {},
                    __CURSOR="request",
                    __REALTIME_TIMESTAMP=str(int(now * 1e6)),
                    _SYSTEMD_UNIT="traefik.service",
                    MESSAGE=json.dumps(
                        {
                            "ClientHost": "192.0.2.1",
                            "RequestPath": "/test?SECRET",
                            "DownstreamStatus": 200,
                        }
                    ),
                ),
                cfg["host"],
            )
            spool = archive.spool_for(cfg)
            archive.seal_tiers(spool, [*records, http], "last", cfg["host"], now)
            self_records = [*records, records[0]]
            spool.append(self_records, "last")  # Uncertain receipt replay.
            with patch.object(archive, "heartbeat"):
                archive.upload(cfg, client)
            assert len(list(spool.ready.iterdir())) == 3, (
                "remote receipt must not discard unindexed evidence"
            )
            snapshots = client.run("snapshots", "--json", json_result=True)
            assert len(snapshots) == 2
            assert sum(archive.CRITICAL_TAG in s["tags"] for s in snapshots) == 1
            # Prove that HTTP bytes are absent from the longer retained snapshot.
            for snap in snapshots:
                target = root / snap["id"]
                client.run("restore", snap["id"], "--target", str(target))
                out = io.BytesIO()
                archive.verify_tree(target, out)
                sources = {
                    json.loads(line)["source"] for line in out.getvalue().splitlines()
                }
                assert (
                    ("http" not in sources)
                    if archive.CRITICAL_TAG in snap["tags"]
                    else ("host_audit" not in sources)
                )
            access.deliver(cfg, spool)
            assert not list(spool.ready.iterdir()), (
                "both verified receipts permit queue cleanup"
            )
            assert (
                int(query('source:="host" | stats count_uniq(event_id) as n')[0]["n"])
                == 3
            )
            summary = query(
                'source:="host"' + access.DEDUP + " | stats by (event) count() as n"
            )
            assert {row["event"]: int(row["n"]) for row in summary} == {
                "host_auth": 2,
                "host_file_change": 1,
            }
            dashboard = json.loads(
                (
                    Path(__file__).absolute().parents[1]
                    / "dashboards/shared/host-access-audit.json"
                ).read_text()
            )
            for panel in dashboard["panels"]:
                for target in panel.get("targets", []):
                    if target.get("queryType") == "instant":
                        expr = (
                            target["expr"]
                            .replace("${host:doublequote}", '""')
                            .replace("${identity:doublequote}", '""')
                        )
                        assert query(expr), "real dashboard query must produce evidence"
            process.kill()
            process.wait(timeout=10)
            start()
            assert (
                int(query('source:="host" | stats count_uniq(event_id) as n')[0]["n"])
                == 3
            ), "acknowledged search must survive SIGKILL"
            export = root / "host-export.jsonl"
            access.export(
                cfg,
                SimpleNamespace(
                    since=(datetime.now(UTC) - timedelta(days=1)).isoformat(),
                    until=(datetime.now(UTC) + timedelta(days=1)).isoformat(),
                    page_size=1,
                    target=str(export),
                    kind="host",
                ),
            )
            rows = [json.loads(line) for line in export.read_text().splitlines()]
            assert len(rows) == len({row["event_id"] for row in rows}) == 3
            assert [r["occurred_us"] for r in rows] == sorted(
                r["occurred_us"] for r in rows
            )
            assert "SECRET" not in export.read_text()
            print(
                "Host search, replay, tier separation, checkpoint/SIGKILL, export and restic recovery passed"
            )
        finally:
            if process is not None and process.poll() is None:
                process.terminate()
                process.wait(timeout=10)
            log.close()


if __name__ == "__main__":
    main()
