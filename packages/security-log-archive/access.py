"""Allowlisted local search projection and independently acknowledged delivery."""

import fcntl
import base64
import ipaddress
import json
import os
import re
import sqlite3
import ssl
import tempfile
import time
import urllib.parse
import urllib.request
from datetime import UTC, datetime
from pathlib import Path

from model import (
    HOST_NUMBERS,
    HOST_SOURCES,
    HOST_TEXT,
    ArchiveError,
    ErrorReason,
    Spool,
    encoded,
)

DEDUP = " | stats by (event_id) row_any() as audit_row | unpack_json from audit_row | delete audit_row"
ORDER_ALPHABET = str.maketrans("0123456789abcdef", "abcdefghijklmnop")


def project(record, *, host_security=False):
    """Project sealed evidence; never promote caller headers to identity claims."""
    source, event = record.get("source"), record.get("event")
    is_host = host_security and source in HOST_SOURCES
    # Replayed segments may predate journal-origin validation in normalize().
    if is_host and source in {"ssh", "sudo"} and record.get("uid") != "0":
        return None
    if source not in {"http", "archive", "unparsed"} and not is_host:
        return None
    timestamp = record.get("journal_time_us", "")
    if (
        not isinstance(timestamp, str)
        or not timestamp.isdecimal()
        or not 0 < int(timestamp) < 10**18
    ):
        raise ArchiveError(ErrorReason.SEARCH_TIMESTAMP_INVALID)
    result = {
        "event_id": record["id"],
        # LogsQL sorts naturally, while string_range is lexical. An alphabet
        # without digit runs makes both orders agree for keyset pagination.
        "event_order": record["id"].translate(ORDER_ALPHABET),
        "timestamp": timestamp,
        "occurred_us": int(timestamp),
        "host": record["host"],
        "source": "traefik" if source == "http" else "archive",
        "event": event,
        "_msg": event,
        "service": "collection",
    }
    if is_host:
        result.update(source="host", service=source, origin_source=source)
        for key in (
            "boot_id",
            "uid",
            "pid",
            "unit",
            "login_uid",
            "audit_session",
            "session",
        ):
            if key in record:
                result["journal_" + key] = record[key]
        data = record["data"]
        for key in (
            *HOST_TEXT,
            *HOST_NUMBERS,
            "exe_hex",
            "path_hex",
            "cwd_hex",
            "reason",
            "user",
            "actor",
            "tty",
            "executable",
            "method",
            "source_port",
            "connection_id",
            "reported_identity",
            "identity_provenance",
            "dropped",
        ):
            if key in data:
                result[key] = data[key]
        result["identity"] = (
            data.get("acct") or data.get("user") or data.get("actor") or "unknown"
        )
        result["identity_source"] = (
            "daemon_report" if result["identity"] != "unknown" else "unavailable"
        )
        return result
    if source != "http":
        # The original gap reason/cursor and schema metadata remain in the
        # independent segment. Search needs only bounded status, never MESSAGE.
        return result
    data = record["data"]
    result.update(
        # The request's provider-qualified service survives route changes and
        # retries. Current configuration must never relabel sealed history.
        service=data.get("ServiceName") or "unmapped",
        identity="unknown",
        identity_source="unavailable",
        authentication_result="unobserved",
        authorization_result="unobserved",
        source_ip="unknown",
        source_ip_provenance="unavailable",
    )
    try:
        result["source_ip"] = str(ipaddress.ip_address(data.get("ClientHost", "")))
        result["source_ip_provenance"] = "connection_peer"
    except ValueError:
        pass
    for field, original in {
        "peer_address": "ClientAddr",
        "router": "RouterName",
        "entrypoint": "entryPointName",
        "protocol": "RequestProtocol",
        "request_start": "StartUTC",
        "request_host": "RequestHost",
        "method": "RequestMethod",
        "path": "RequestPath",
        "user_agent": "User-Agent",
        "status": "DownstreamStatus",
        "duration_ns": "Duration",
        "response_bytes": "DownstreamContentSize",
        "request_bytes": "RequestContentSize",
    }.items():
        if original in data:
            result[field] = data[original]
    result["failure"] = int(400 <= result.get("status", 0) <= 599)
    return result


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        raise ArchiveError(ErrorReason.SEARCH_PROTOCOL_INVALID)


def post(
    port, path, body, content_type, max_bytes=65536, *, auth=None, tls_ca_file=None
):
    # No proxy environment or redirect may send personal data beyond loopback.
    if not isinstance(port, int) or isinstance(port, bool) or not 1 <= port <= 65535:
        raise ArchiveError(ErrorReason.SEARCH_PROTOCOL_INVALID)
    headers = {"Content-Type": content_type}
    if auth is not None:
        password = Path(auth["password_file"]).read_text().strip()
        token = base64.b64encode((auth["username"] + ":" + password).encode()).decode()
        headers["Authorization"] = "Basic " + token
    request = urllib.request.Request(
        f"{'https' if tls_ca_file else 'http'}://127.0.0.1:{port}{path}",
        data=body,
        headers=headers,
        method="POST",
    )
    handlers = [urllib.request.ProxyHandler({}), NoRedirect()]
    if tls_ca_file:
        handlers.append(
            urllib.request.HTTPSHandler(
                context=ssl.create_default_context(cafile=tls_ca_file)
            )
        )
    opener = urllib.request.build_opener(*handlers)
    with opener.open(request, timeout=5) as response:
        if response.status not in {200, 204}:
            raise ArchiveError(ErrorReason.SEARCH_PROTOCOL_INVALID)
        value = response.read(max_bytes + 1)
        if len(value) > max_bytes:
            raise ArchiveError(ErrorReason.SEARCH_PROTOCOL_INVALID)
        return value


def search_post(search, *args, reader=False, **kwargs):
    if search.get("tls_ca_file"):
        kwargs["tls_ca_file"] = search["tls_ca_file"]
    auth = search.get("read_auth" if reader else "write_auth")
    return post(
        search["port"], *args, **kwargs, **({"auth": auth} if auth is not None else {})
    )


def checkpoint(port, rows, auth=None, tls_ca_file=None):
    """Persist data and stream indexes before allowing a durable receipt."""
    days = sorted(
        {
            datetime.fromtimestamp(row["occurred_us"] // 1_000_000, UTC).strftime(
                "%Y%m%d"
            )
            for row in rows
        }
    )
    for day in days:
        # Snapshot creation flushes data/index parts to files and syncs their
        # manifests. Query visibility and /internal/force_flush do not do this.
        created = json.loads(
            search_post(
                {"port": port, "write_auth": auth, "tls_ca_file": tls_ca_file},
                "/internal/partition/snapshot/create",
                urllib.parse.urlencode({"partition_prefix": day}).encode(),
                "application/x-www-form-urlencoded",
            )
        )
        if (
            not isinstance(created, list)
            or len(created) != 1
            or not isinstance(created[0], str)
            or not created[0]
            or len(created[0]) > 4096
        ):
            raise ArchiveError(ErrorReason.SEARCH_CHECKPOINT_INVALID)
        snapshot = Path(created[0])
        if snapshot.parent.name != "snapshots" or snapshot.parent.parent.name != day:
            raise ArchiveError(ErrorReason.SEARCH_CHECKPOINT_INVALID)
        # These hardlinks are a persistence barrier, not an additional archive.
        # A cleanup failure also leaves delivery pending; orphaned snapshots
        # expire via the dedicated database's snapshotsMaxAge setting.
        search_post(
            {"port": port, "write_auth": auth, "tls_ca_file": tls_ca_file},
            "/internal/partition/snapshot/delete",
            urllib.parse.urlencode({"path": created[0]}).encode(),
            "application/x-www-form-urlencoded",
        )


def deliver_segment(search, spool, name, expected):
    """Verify and checkpoint one segment; its caller owns the receipt."""
    header, payload = spool.read_segment(spool.ready / name)
    if header != expected:
        raise ArchiveError(ErrorReason.SEALED_METADATA_CHANGED)
    rows = []
    for line in payload.splitlines():
        row = project(
            json.loads(line), host_security=search.get("host_security", False)
        )
        if row is not None:
            row["delivery_segment"] = name
            rows.append(row)
    if rows:
        search_post(
            search,
            "/insert/jsonline?_time_field=timestamp&_msg_field=_msg&_stream_fields=host,source,service",
            b"".join(encoded(row) + b"\n" for row in rows),
            "application/stream+json",
        )
        query = urllib.parse.urlencode(
            {
                "query": f"delivery_segment:={json.dumps(name)} | stats count_uniq(event_id) as accepted"
            }
        ).encode()
        # VictoriaLogs buffers ingestion; HTTP success alone also
        # does not prove that timestamps/rows survived validation.
        count = len({row["event_id"] for row in rows})

        def readback_matches():
            response = search_post(
                search,
                "/select/logsql/query",
                query,
                "application/x-www-form-urlencoded",
            )
            values = [json.loads(line) for line in response.splitlines()]
            return len(values) == 1 and int(values[0]["accepted"]) == count

        for _ in range(20):
            if readback_matches():
                break
            time.sleep(0.2)
        else:
            raise ArchiveError(ErrorReason.SEARCH_READBACK_MISMATCH)
        checkpoint(
            search["port"], rows, search.get("write_auth"), search.get("tls_ca_file")
        )
        # A restarted backend may successfully snapshot an empty
        # partition after losing the rows seen by the first query.
        if not readback_matches():
            raise ArchiveError(ErrorReason.SEARCH_READBACK_MISMATCH)


def deliver(cfg, spool=None):
    search = cfg["local_search"]
    spool = spool or Spool(
        cfg["state_dir"],
        cfg["buffer_bytes"],
        cfg["min_free_bytes"],
        cfg["host"],
        local_required=True,
    )
    with (spool.root / "search.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return
        try:
            rejected = False
            # Keep current data first while rotating bounded backlog attempts
            # across invocations, including when old evidence keeps rejecting.
            for name, expected in spool.local_attempts():
                try:
                    deliver_segment(search, spool, name, expected)
                except ArchiveError as error:
                    if error.reason is not ErrorReason.SEARCH_READBACK_MISMATCH:
                        raise
                    # HTTP acceptance can permanently omit expired rows. Keep
                    # their evidence/receipt pending, but attempt other segments.
                    if not rejected:
                        rejected = True
                        spool.count("search_failures")
                    continue
                spool.acknowledge_local([(name, expected)])
            if rejected:
                raise ArchiveError(ErrorReason.SEARCH_READBACK_MISMATCH)
        except Exception:
            if not rejected:
                spool.count("search_failures")
            raise


def export(cfg, args):
    """Keyset-page stable IDs, then emit a complete chronological JSONL export."""
    bounds = []
    for value in (args.since, args.until):
        try:
            parsed = datetime.fromisoformat(value.replace("Z", "+00:00"))
        except ValueError:
            raise ArchiveError(ErrorReason.EXPORT_INTERVAL_INVALID) from None
        if parsed.tzinfo is None:
            raise ArchiveError(ErrorReason.EXPORT_INTERVAL_INVALID)
        bounds.append(parsed)
    if bounds[0] >= bounds[1] or not 1 <= args.page_size <= 1000:
        raise ArchiveError(ErrorReason.EXPORT_INTERVAL_INVALID)
    target = Path(args.target)
    if target.exists():
        raise ArchiveError(ErrorReason.EXPORT_TARGET_EXISTS)
    partial = Path(str(target) + ".partial")
    search = cfg["local_search"]
    selected = (
        'source:="host"'
        if getattr(args, "kind", "requests") == "host"
        else 'source:="traefik" event:="http_access"'
    )
    selector = f"_time:[{json.dumps(bounds[0].isoformat())}, {json.dumps(bounds[1].isoformat())}) {selected}"

    def count_records():
        body = urllib.parse.urlencode(
            {"query": selector + " | stats count_uniq(event_id) as records"}
        ).encode()
        rows = [
            json.loads(line)
            for line in search_post(
                search,
                "/select/logsql/query",
                body,
                "application/x-www-form-urlencoded",
                reader=True,
            ).splitlines()
        ]
        if len(rows) != 1:
            raise ArchiveError(ErrorReason.EXPORT_RESPONSE_INVALID)
        return int(rows[0]["records"])

    expected_count = count_records()
    with tempfile.TemporaryDirectory(prefix="access-export-") as scratch:
        db = sqlite3.connect(Path(scratch) / "export.sqlite")
        try:
            db.execute(
                "CREATE TABLE events (id TEXT PRIMARY KEY, timestamp INTEGER, payload BLOB)"
            )
            lower = ""
            while True:
                query = (
                    selector
                    + f' event_id:string_range({json.dumps(lower)}, "g")'
                    + DEDUP
                    + f" | sort by (event_order) | limit {args.page_size}"
                )
                body = urllib.parse.urlencode({"query": query}).encode()
                response = search_post(
                    search,
                    "/select/logsql/query",
                    body,
                    "application/x-www-form-urlencoded",
                    reader=True,
                    max_bytes=32 * 1024**2,
                )
                rows = [json.loads(line) for line in response.splitlines()]
                if not rows:
                    break
                if len(rows) > args.page_size:
                    raise ArchiveError(ErrorReason.EXPORT_RESPONSE_INVALID)
                previous = lower
                for row in rows:
                    identity = row["event_id"]
                    if (
                        not re.fullmatch(r"[a-f0-9]{64}", identity)
                        or identity < lower
                        or identity <= previous
                    ):
                        raise ArchiveError(ErrorReason.EXPORT_RESPONSE_INVALID)
                    occurred = datetime.fromisoformat(
                        row["_time"].replace("Z", "+00:00")
                    )
                    if occurred.tzinfo is None:
                        raise ArchiveError(ErrorReason.EXPORT_RESPONSE_INVALID)
                    delta = occurred - datetime(1970, 1, 1, tzinfo=UTC)
                    microseconds = (
                        delta.days * 86400 + delta.seconds
                    ) * 1_000_000 + delta.microseconds
                    db.execute(
                        "INSERT INTO events VALUES (?,?,?)",
                        (identity, microseconds, encoded(row)),
                    )
                    previous = identity
                db.commit()
                # All IDs have exactly 64 hex characters; appending '0' skips
                # this ID without excluding any next ID, even at equal times.
                lower = previous + "0"
            actual_count = db.execute("SELECT count(*) FROM events").fetchone()[0]
            if actual_count != expected_count or count_records() != expected_count:
                raise ArchiveError(ErrorReason.EXPORT_CHANGED)
            with os.fdopen(
                os.open(partial, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "wb"
            ) as output:
                for (payload,) in db.execute(
                    "SELECT payload FROM events ORDER BY timestamp,id"
                ):
                    output.write(payload + b"\n")
                output.flush()
                os.fsync(output.fileno())
            # A concurrently created destination must not be overwritten.
            os.link(partial, target)
            partial.unlink()
        finally:
            db.close()
