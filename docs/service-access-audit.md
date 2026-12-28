# Service access audit

## Metadata

**Author:** zeno and Codex. **Date:** 2026-12-11 (Europe/Oslo).
**Status:** approved product requirements; staged implementation, disabled pending
operational acceptance. Reviewers: repository PR reviewers.

## Context

The approved requirements retain individual requests for one configurable year,
including requests within existing sessions. Routine activity is grouped by day,
service, identity and source IP, with first/last activity, counts, failures and
chronological investigation. Searchable local records and an independent copy
must survive Blizzard disk loss. Prefer existing subscriptions; paid additions
require a cost and coverage proposal before provisioning.

[Host access audit](host-access-audit.md) separately adds host security metadata
to the same acknowledged search consumer. HTTP queries still select only
Traefik request events. New critical host snapshots retain 730 days independently;
ordinary request snapshots and local search keep the configurable 365-day policy.

Cloudflare Overview's latest-login table stores the latest observation for each
identity/application/decision, queries local Prometheus, and retains identities
for eight days. Its datasource selector does not turn that table into a request
archive. Authentication attempts and requests inside a session are different
events. Unknown identity does not establish unauthorized access.

The existing [security-log archive](security-log-archive.md) already projects
Traefik requests, seals durable segments, records cursor gaps and verifies remote
receipts. Reuse that collector and append-only restic destination. Add an
independently scheduled local search consumer of the same sealed records, rather
than a second journal reader or off-host uploader. Both consumers must acknowledge
a segment before it is removed locally when search is enabled.

The local endpoint is authenticated even though it binds to loopback. A vmauth
gateway separates read access from indexing/checkpoint access. VictoriaLogs has
an independent backend credential, protecting it from direct localhost bypass.
Grafana and Prometheus use the generated reader credential; Prometheus scrapes
`/logs/metrics`. Reader/indexer credentials cannot delete logs. Private per-host
credentials live under `/var/lib/service-access-logs-auth`, outside the Nix store;
ordinary local users cannot read them. See the
[host audit delivery boundary](host-access-audit.md#shared-delivery-and-retention)
for permissions and acceptance tests.

## Functional requirements

- FR-1: MUST retain each selected Traefik request, without sampling successes
  or requiring a new authentication. Stable IDs MUST derive from host and journal
  cursor; HTTP, authentication and collection-status events MUST stay distinct.
- FR-2: MUST default local and independent retention to 365 days and expose
  a common configurable retention period. MUST NOT thin archive snapshots.
- FR-3: MUST expose collection coverage and gaps for Cloudflare, bypass,
  LAN, Tailscale, direct guest/host ports and requests denied at the edge.
- FR-4: MUST preserve observed peer, connection details and provenance.
  MUST NOT infer identity from an IP, Host header, ClientUsername, cookie or
  unvalidated forwarded/Access headers. Current proxy identity is `unknown`;
  authentication and authorization results are `unobserved` independently of
  HTTP status. A future authenticated producer must validate identity first.
- FR-5: MUST deliver safe request projections to a loopback-only VictoriaLogs
  instance, separately from the existing 90-day security-event database. MUST
  reuse independent archive preservation/recovery and keep admin credentials off
  Blizzard. Remote and local outages MUST NOT block the other consumer.
- FR-6: MUST provide daily summaries and chronological detail from actual
  logs, deduplicating stable event IDs before counting. The dashboard MUST state
  coverage, UTC day boundaries, filter behavior and display limits. A paged query
  MUST allow complete export beyond the Grafana display limit.
- FR-7: MUST retain delivery acknowledgements durably, retry incomplete
  delivery, bound the queue and expose stale collection, search, remote delivery,
  queue pressure, parser failures and cursor gaps. Search acknowledgement MUST
  require both the expected distinct read-back count and a completed disk
  checkpoint for every affected UTC partition. Query visibility alone MUST NOT
  allow local acknowledgement or shared-segment garbage collection.

## Non-functional requirements

- **NFR-1:** No credentials, cookies, authorization/identity headers, query strings,
  fragments, request bodies or raw messages enter the search projection. Text is
  bounded by the existing archive allowlist; paths and User-Agent remain sensitive.
- **NFR-2:** Keep the existing 16 MiB segment / 128 MiB batch / 20 GiB default
  spool bounds and 5 GiB free-space reserve. Search runs every minute; healthy
  delivery target is five minutes. Neither timing nor annual capacity is accepted
  until measured on Blizzard. A full queue pauses collection without deleting
  undelivered evidence; journal rotation can then produce a visible gap.
- **NFR-3:** Search and archive remain disabled until measured capacity, destination
  isolation, recovery and explicit activation acceptance. Search enablement MUST
  require an explicit disk budget; no unmeasured disk allocation is assumed.
- **NFR-4:** Only host/source/service are search stream labels. User, IP, path and
  event ID MUST remain fields, not Prometheus labels or stream labels.

## Acceptance criteria

### AC-1: (FR-1, FR-4, NFR-1)

Given successful and failed proxy requests with
forged identity/forwarded headers and credentials, when projected, then each
has its stable ID, actual HTTP status and observed peer, unknown identity and
no forbidden payload. A caller's Host must not select the service name.

### AC-2: (FR-5, FR-7)

Given independent local and remote consumers, when either
fails or restarts, then the other can acknowledge its own batches and segments
remain until both receipts exist. An uncertain local response retries; query
deduplication prevents inflated request counts. An abrupt database restart
after both receipts and segment removal MUST preserve the searchable requests;
a restart before checkpoint completion MUST leave local delivery pending.

### AC-3: (FR-2)

Given a configured retention and an older maintenance plan,
when retention increases, then applying the old shorter plan is rejected and
all snapshots inside the configured window are preserved.

### AC-4: (FR-6)

Given same-day requests, multiple services/IPs/days and a
replayed event, when querying the real VictoriaLogs fixture, then daily counts,
failures and first/last match distinct requests, chronological detail preserves
them and paged export returns every distinct request exactly once.

### AC-5: (FR-3, FR-7)

Given a missing cursor or unsupported selected record,
when collected, then gap/schema evidence remains visible alongside request
history. The coverage inventory includes direct routes even without a collector.

### AC-6: (NFR-2, NFR-3)

Given disabled host configuration, when evaluated, then no new services
activate; enabling search without archive or an explicit disk budget fails
evaluation. Existing spool pressure/recovery tests continue passing.

## Edge cases

- EC-1: JSON ingestion may return HTTP 200 while dropping invalid/expired
  rows. Verify distinct IDs using a stable segment field before acknowledging;
  retain the segment and report failure if rows are missing. A read-back rejection
  must not prevent unrelated eligible segments from reaching search.
- EC-2: A crash after ingest and before the local receipt replays a segment.
  Deduplicate event IDs at query/export time; there is no exactly-once promise.
- EC-3: Missing or invalid timestamps/IPs must not be replaced with a claimed
  authenticated client. Invalid timestamps fail delivery visibly; the remote copy
  can still proceed. Retention rejects over-age replay locally until investigated.
- EC-4: Remote outage, local database outage and journal rotation use separate
  receipt/progress signals. Ordinary database process crashes must not lose
  acknowledged rows. Losing the database volume after acknowledgement needs
  restoration from independent archives; receipts are not replicas of the index.
- EC-5: A compromised source can forge future records and local health.
  Previously delivered archive objects require server-side overwrite/delete
  protection. Only an independent recovery exercise proves this boundary.

## API contracts

No public API or authentication policy is introduced.

```typescript
interface SearchRequest {
  // POST /insert/jsonline, application/stream+json, loopback only
  // _time_field=timestamp, _msg_field=_msg, _stream_fields=host,source,service
  lines: AccessRecord[];
}
interface SearchReceipt {
  // POST /select/logsql/query: delivery_segment:<name> | stats count_uniq(event_id)
  accepted: number; // MUST equal expected distinct records
}
// POST /internal/partition/snapshot/create, partition_prefix=YYYYMMDD,
// once per affected day; exactly one matching path is required.
type PartitionCheckpointResponse = string[];
// POST /internal/partition/snapshot/delete removes that returned path before ACK.
// Errors: failed read-back, checkpoint or cleanup => no local ACK; retry later.
// CLI errors expose constant phase/reason diagnostics, never payloads/URLs.
```

## Data models

| Field | Type | Constraints |
|---|---|---|
| event_id, event_order | string | Existing host/cursor SHA-256; order-preserving letter key for consistent pagination |
| timestamp, occurred_us | string, integer | Journal microseconds, original occurrence time; numeric chronological sort |
| host, source, service | string | Trusted host; source `traefik` or `archive`; request's sealed Traefik `ServiceName`, including provider suffix, or `unmapped`; archive status uses `collection` |
| event | string | `http_access`, archive watermark/gap, or bounded schema status |
| identity, identity_source | string | `unknown`, `unavailable` until verified identity collection exists |
| source_ip, source_ip_provenance | string | Valid observed peer or `unknown`; `connection_peer` or `unavailable` |
| peer_address, router, entrypoint, protocol | string | Bounded origin connection evidence |
| request_host, method, path, user_agent | string | Allowlisted; Host is caller input; path excludes query/fragment |
| status, failure, duration_ns, response_bytes | number | Valid finite producer numbers; failure means HTTP status 400-599, not an auth verdict |
| authentication_result, authorization_result | string | `unobserved`; independent of HTTP failure |
| delivery_segment | string | Immutable segment filename; read-back receipt correlation, not a stream label |
| local_delivery | SQLite row | Segment name; receipt committed before garbage collection |

## Coverage inventory

This is a source map, not a claim that any collector is enabled or that a VM is
running. The generated `/etc/security-log-archive/access-coverage.json` records
each configured MicroVM's enablement, guest IP/primary port, host port forwards
and publication. The inventory's router-to-service mappings describe current
Traefik dynamic configuration. Search attribution instead uses the `ServiceName`
sealed with each request (for example, `immich@file`), so route changes cannot
relabel queued records or receipt retries. Provider suffixes distinguish names
from different providers. A missing or empty `ServiceName` remains `unmapped`;
neither current router configuration nor supplied Host headers fill it in.

| Route / services | Collection and identity evidence | Remaining gap |
|---|---|---|
| Published MicroVMs: search, requests, tautulli, git, series, movies, indexer, subs, books, sab, ff, matrix, photos, id | Traefik journal; request metadata and observed socket peer; identity unknown | Cloudflare visitor IP/identity not validated by this projection |
| Host routes: dashboard, metrics, lingarr, nominatim, Matrix discovery | Same Traefik collector; sealed producer service and router names | Same attribution boundary; requests without a producer service grouped as unmapped |
| Cloudflare IP bypass or existing Access session reaching Traefik | Same ordinary request collector, without requiring authentication events | Cannot distinguish bypass from authenticated session at origin |
| LAN / Tailscale through Traefik | Same collector; observed peer; no inferred owner | Application actions and identity require service-local evidence |
| Direct guest IP / forwarded host port: qBittorrent, SABnzbd, Firefox, Immich, Jellyfin; any permitted direct guest route | Not observed by Traefik; record configured guest endpoints and forwards in coverage inventory | Requires service-native request collection with tested identity/IP handling; no firewall/publication changes in this stage |
| Disabled publications/workloads and reserved FlareSolverr | Registry/configuration inventory only | Reassess collection before enablement; FlareSolverr is embedded in Prowlarr |
| Cloudflare-denied, challenged or cache-served requests not reaching origin | Cloudflare HTTP export needed | Existing authentication polling cannot fill request history |
| Non-HTTP DNS, WireGuard, SSH, browser desktop internals | Selected SSH/security metadata already has its separate archive contract | Not HTTP request records; application-internal actions need separate designs |

Cloudflare read-only refresh on 2026-12-11 returned 25 Access apps, no account-level
Logpush jobs, and field metadata for `access_requests` and `http_requests`.
Available field metadata does not prove subscription entitlement, active export
or identity completeness. HTTP field metadata includes request/IP/Ray ID fields;
Access fields include email, decision, IP and Ray ID. Keep authentication events
separate; do not count both as requests or join a latest login to later requests.

## Implementation and validation plan

1. Preserve the shared segment format and source allowlist. Add the local search
   consumer, separate durable receipts and configurable retention. Test failures,
   replay, spool pressure and retention changes before enabling any host role.
1. Provision a separate loopback VictoriaLogs instance/datasource and dashboard
   behind the archive search opt-in. Keep the existing security database's limits.
   Add deduplicated daily summaries, ascending detail, filters and full export.
1. Run unit, protocol and real local VictoriaLogs query fixtures. Validate Nix
   configuration with the normal private-input CI. Local source/static evidence
   is separate from host builds, activation and production acceptance.
1. Restore approved read-only Blizzard access; measure seven representative days
   with the archive `size` command, journal coverage, filesystem and independent
   quota. Record projected local/year and remote/year plus 25% allowance while
   leaving 20% quota free. Include restic snapshot/index overhead and 72-hour
   interrupted delivery in the existing 20 GiB spool budget. Do not shrink the
   agreed year to fit the old 10 GiB security-log target.
1. Complete the archive runbook's append-only provider and independent recovery
   tests, pinned SSH host key, unrelated admin/upload credentials, independent
   recovery bundle and external heartbeat acceptance. Set repository ID on both
   hosts, explicit measured search disk budget and matching retention.
1. Before all-route acceptance, add tested service-native collectors for direct
   guest/host-port traffic and eligible Cloudflare exports. Each addition needs a
   trusted schema, buffering, replay key and coverage/correlation test. A source
   that duplicates a proxy observation must not inflate the request summary.
1. Activate only on separate user instruction. Generate marked requests over
   every covered route, deny requests before origin, interrupt each sink, rotate
   journals, restore with Blizzard unavailable, and verify real Grafana rendering,
   export, alert delivery and capacity. Record remaining unsupported routes.

## Costs and live evidence

No paid resource or Cloudflare policy change is provisioned here. Existing
rsync.net capacity is unmeasured. [Cloudflare's current Logpush pricing](https://developers.cloudflare.com/logs/logpush/pricing/)
lists self-service export on Free/Pro/Business: 25 GB/account/month included for
external export, then $0.10/GB, excluding destination charges. As an illustrative
proposal, 60 GB/month external export would be $3.50/month for export alone.
Account entitlements and real volume still need verification before approval.

Read-only Blizzard inspection on 2026-12-11 again required a fresh Tailscale SSH
identity check before commands ran. The Grafana connector attempted unavailable
localhost:3000. No deployed volume, disk budget, live dashboard or recovery was
measured; these connection failures do not establish a production outage.

## Operation and complete export

Set `sys.services.securityLogArchive.localSearch.enable` only after the listed
acceptance gates; it also requires archive enablement, a provisioned repository
ID and an explicit measured `localSearch.maxDiskBytes`. Set `retentionDays` to
the same reviewed value on Blizzard and Snowfall. `/etc/security-log-archive/access-coverage.json`
is a configuration inventory, not a network reachability measurement.

After authorized activation, inspect the units and numeric metrics:

```bash
systemctl status security-log-archive-collector security-log-archive-upload security-log-archive-search service-access-logs
cat /var/lib/prometheus-node-exporter/security-log-archive/archive.prom
```

Search and remote acknowledgements are independent. After successful read-back,
delivery requests a temporary snapshot of each affected UTC partition. The
[VictoriaLogs snapshot API](https://docs.victoriametrics.com/victorialogs/#partitions-lifecycle)
flushes data and index parts to disk and syncs their metadata before returning.
Delivery removes only those newly created snapshots, then rechecks the distinct
count before committing its local receipt. This detects a backend restart between
the initial read-back and checkpoint. A query or `/internal/force_flush` alone establishes visibility, not
this persistence boundary. No acknowledgement depends on sleeping for the
background flush interval.

Checkpoint or cleanup failure keeps the segment pending for retry; replay IDs
remain stable. A database process crash after local acknowledgement preserves
the indexed records. Rebuilding a lost database volume still requires independent
archive recovery and re-import of the verified request projections. Do not delete
shared segments to free space. The current bounded spool cannot guarantee a
year during a destination outage; the 72-hour target must be measured separately.

Delivery tries the newest selected segment first so slow rejected backlog cannot
consume the worker's time budget before current data is attempted. Remaining
attempts rotate through pending backlog using a durable cursor and a fixed cycle
boundary. New arrivals cannot continually extend a cycle or let retained
rejections occupy every future batch. The cursor advances before each backlog
attempt so an interrupted worker resumes with the next candidate; it is scheduling
state, not a receipt. A candidate that will not fit the remaining 128 MiB sealed
byte allowance waits for the next turn rather than being repeatedly skipped in
favor of smaller seals. The newest reservation does not advance that cursor.
A read-back rejection leaves that segment pending while other selected segments
are attempted.
Any such rejection still fails the run and increments the failure counter, even
when fresh segments succeed; oldest-pending age remains visible. The acknowledged
progress watermark never moves backwards during backlog delivery. Expired or
partially accepted segments are not silently acknowledged or discarded. Investigate
the missing rows and retention policy; an approved larger retention window can
allow retained evidence to drain. Disabling search can discard its local backlog
and is not a recovery procedure.

Checkpoint snapshots use hard links and are not independent backups. The
dedicated database expires orphaned checkpoints with `-snapshotsMaxAge=10m` if a
worker dies before cleanup. Include checkpoint I/O, metadata and temporary pinned
parts in pre-activation disk and delivery-latency measurements. The runtime
fixture delays background flushing for an hour and SIGKILLs the database before
checkpointing and immediately after both receipts, testing retry and persistence
without a graceful shutdown or retained spool hiding lost rows. This verifies
process-crash recovery, not hardware or filesystem failure tolerance.

To pause local delivery while retaining its queue, stop the
`security-log-archive-search.timer` and wait for the search service to finish;
leave `localSearch.enable` set. Disabling `localSearch` removes the second-receipt
requirement: opening the spool can then discard remote-acknowledged segments
that are still pending locally. Re-enabling search does not backfill those
discarded segments. Drain local delivery before disabling it if local history
must be complete, or plan verified recovery from the independent archive.

Grafana previews the first 1,000 daily groups and first 1,000 matching requests,
oldest first. Service, identity and source IP filters use exact values; blank
means all values. The three tables extract the plugin's nested `labels` object
into columns and preserve the time field and backend row order. A summary row
links to its exact service/identity/IP group across the full selected time range,
not just the clicked UTC day. Use filters/time range for navigation and the CLI
for complete chronological history. CLI export includes every distinct request
in its absolute interval; it does not inherit Grafana textbox filters. For a consistent
export, pause only the search delivery timer and wait for its service to finish,
then export a fixed absolute interval. The exporter pages by stable ID, checks
the distinct count before/after, and sorts the complete result by occurrence
time and ID in temporary SQLite storage; it fails on changed counts or partial
pages. It does not provide a transactional snapshot during concurrent backfill
or retention. Restart the search timer after the export. These maintenance steps
are operator actions, not part of automatic export.

```bash
archive_package=$(nix build .#packages.x86_64-linux.security-log-archive --no-link --print-out-paths)
archive_config=$(nix build .#nixosConfigurations.blizzard.config.sys.services.securityLogArchive.clientConfigFile --no-link --print-out-paths)
"$archive_package/bin/security-log-archive" --config "$archive_config" search-export \
  --since 2026-12-10T00:00:00Z --until 2026-12-12T00:00:00Z \
  --target /secure/investigation/requests.jsonl
```

The destination must be new. It is mode 0600; a write interrupted after paging
leaves a `.partial` file. Bound the interval to available scratch disk and query
resources. Paths, IPs and User-Agent remain sensitive even after projection.
CLI failures expose fixed reason codes such as `search_timestamp_invalid`,
`search_readback_mismatch`, `search_checkpoint_invalid`, `export_target_exists`
and `export_response_invalid`. Check the sealed timestamp, ingestion count,
checkpoint response, destination or paging contract respectively; payloads,
backend responses and private paths are never included in these diagnostics.
The search capacity alert warns at 80% of the disk budget or read-only storage.
Review local storage pressure and oldest available history against the approved
year; a VictoriaLogs disk cap can expire data earlier than its retention period.

Local checks are included in the existing `security-log-archive` flake check:

```bash
python3 -B tests/security_log_archive_test.py
python3 -B tests/service_access_audit_test.py
nix build .#checks.x86_64-linux.security-log-archive --no-link
nix build .#checks.x86_64-linux.security-log-archive-runtime --no-link
```

The check also runs the real VictoriaLogs retry/deduplication fixture and a
source-level frontend fixture against datasource 0.34.0 and the selected Grafana
release (13.3.3 or 13.3.4). Each release has its own source pin. Both share the
same `extractFields.ts` hash. Version assertions reject unverified releases.
The runtime fixture also exercises expired backlog, a reduced retention window,
partial rejection, fresh arrivals during rejection and subsequent recovery.
Scheduling fixtures use actual default segment/batch bounds with rejected history
larger than a batch, sustained large and small arrivals, stopped arrivals, fixed
cycle boundaries and interrupted workers. They model backend acceptance; the
separate runtime fixture exercises actual VictoriaLogs rejection and recovery.
The frontend fixture models the Go backend's instant frames, executes the pinned
plugin transforms and Grafana field extraction, and checks table values, time,
row order and drill-down field references. It does not establish live Grafana
rendering or authorization; those remain activation acceptance checks.

## Out of scope

- OS-1: Production activation, paid provisioning and Cloudflare policy/export
  mutations require separate authorization; this PR stages reviewable source.
- OS-2: Execution capture, credentials, raw HTTP payloads and application
  internal action reconstruction are outside the request metadata contract.
- OS-3: Direct-route and edge collectors remain explicit implementation work,
  not accepted coverage. This stage must not be described as a complete deployed
  all-route audit system.

Protocol references: [Traefik access fields](https://doc.traefik.io/traefik/reference/install-configuration/observability/logs-and-accesslogs/),
[VictoriaLogs JSON ingestion](https://docs.victoriametrics.com/victorialogs/data-ingestion/),
[LogsQL grouping and deduplication](https://docs.victoriametrics.com/victorialogs/logsql/).
