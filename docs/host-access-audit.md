# Host access and security history

On 2026-12-16 the operator selected authentication/session/privilege metadata
and targeted security-file auditing, with **365 days searchable** and **730
days independently archived for critical host evidence**. HTTP request history
keeps its existing configurable 365-day policy. Interactive execution and
terminal recording are outside this scope.

The implementation is staged and **disabled on Snowfall and Blizzard**. No
host activation, cloud provisioning, paid capacity, key changes or historical
incident remediation is included. Read-only verification on 2026-12-16 could not
reach Blizzard without a new Tailscale SSH identity check; the Grafana connector
refused its configured localhost connection. Effective host retention, source
volume, available quota and live retrieval remain unverified.

## Event coverage and interpretation

| Source | Retained evidence | Limit |
| --- | --- | --- |
| OpenSSH, including the dedicated scanner listener | Accepted/failed method, account, observed IP/port; PAM session open/close; journal boot, login audit/session and unit identifiers | A login does not describe all subsequent actions. Unsupported records retain metadata only. |
| Native audit authentication and sessions | USER_AUTH/ACCT/LOGIN/LOGOUT/START/END and credential events; result, account, executable, peer IP where emitted | Graphical, TTY and daemon coverage depends on native PAM/audit support; verify marked events per login path. |
| Privilege/account/key policy | USER_CMD, password/account/group changes and audit configuration/daemon events; login audit UID (`auid`) separate from process `uid`/`euid`, session, executable and result | Commands and arguments are excluded. Not every application emits account events. File watches complement them. |
| Targeted file writes/attributes | Reserved-key SYSCALL metadata plus correlated PATH/CWD records, original audit timestamp/serial, executable/result and user IDs | Attempted writes are not proof of malicious change. PATH records are evidence records, not additional actions. CWD is context; unresolved dirfd-relative paths are not converted to absolute paths. |
| Tailscale SSH | Bounded connection ID; recognized session line's reported identity, local user and peer with `tailscaled_report` provenance | No identity inference from an IP. Unknown formats retain connection metadata, without authentication URLs or free text. This is not a session transcript. |
| Boot/crash/loss | Kernel boot, panic/fault/OOM/watchdog/segfault classes, PID1 startup/shutdown, journal suppression count, numeric audit health | Original journal time and boot ID are retained; raw crash messages are excluded. Sudden power loss may produce no final event. |

Default watches cover existing accounting files, identity/PAM policy, SSH policy,
normal users' and root's `.ssh` directories, sudo/Polkit policy and audit/journal/
NixOS configuration. The watcher installs native and x86 compatibility `wa`
rules without filtering out service accounts or unset login audit UIDs.
Missing paths are counted and retried once per minute; **no accounting file or
user directory is created**. Missing optional paths alone do not mean auditd has
failed. Inspect the emitted watch report and configured inventory at
`/etc/host-access-audit/coverage.json` before accepting coverage. The inventory
describes configuration, not verified runtime behavior.
Directory symlinks are skipped and counted as unavailable unless they are
Nix-managed `/etc` links into the store. This prevents a user-controlled `.ssh`
link from expanding the watch to an arbitrary tree. Configure the intended
physical directory explicitly when that layout is required.

File changes remain neutral evidence. Recognized x86 syscall/flag combinations
distinguish opens requesting append or truncate, truncate calls, rename and
unlink. Unknown combinations remain `write_or_attribute` (or `open` without
available flags); no pointer/register payload is retained. An append request
does not prove that bytes were appended or that the action was benign. Audit
metadata cannot reconstruct overwritten bytes. Versioned copies of accounting
files would require a separately scoped content-backup policy; this metadata
implementation does not copy those contents.

Watches refer to existing filesystem objects. NixOS generation/symlink changes,
file/directory rotation and recreation need disposable kernel acceptance;
periodic rule reconciliation alone is not proof of uninterrupted inode coverage.
Host-kernel rules do not observe separate MicroVM kernels. Existing direct HTTP
and Cloudflare-edge gaps remain in [service access audit](service-access-audit.md).

## Privacy and bounded local storage

The auditd dispatcher accepts bounded records and emits a strict field
allowlist. It discards EXECVE, PROCTITLE, command strings, raw messages,
credentials and file contents. The archive applies a second allowlist and
requires the expected journal unit/identifier pair. Search uses fields for
accounts, IPs, paths and event IDs; only host/source/service are stream labels.
PIDs, account names, paths, addresses and Tailscale login names remain sensitive.

**Raw native audit and journal storage can still contain process arguments**,
including PROCTITLE records accompanying watched file operations. The selected
scope does not install global audit exclusions, enable full execution capture
or change other readers. Inspect actual audit-file permissions and membership of
groups allowed to read the system journal before activation. Proposed local
audit rotation is five 32-MiB files; journal defaults are persistent, at most
2 GiB/seven days with a 5-GiB free-space reserve. These are ceilings and may
expire history earlier. They do not guarantee seven days or sanitize existing
logs. The wider execution collector stays under its separate disabled
[execution-audit](execution-audit.md) option.

SSH/sudo tags alone do not establish daemon provenance. Their journal sender UID
must be root before account claims enter host evidence; unverifiable new entries
retain journal metadata as unparsed records. Search also excludes untrusted
SSH/sudo records when replaying segments sealed before this validation.

The parser caps individual lines at 64 KiB and pending file correlations at 256
audit IDs, with at most 64 paths and 64 KiB of path/directory values per event.
SYSCALL, PATH and CWD may arrive in any order; paths are emitted with directory
context when EOE or PROCTITLE completes the event. Quoted strings remain literal;
unquoted hex paths and directories preserve their original bytes. The parser
retains `cwd`/`cwd_hex` alongside `path`/`path_hex` through archive and search.
Missing attribution, missing declared paths, eviction, stream closure and events
more than five seconds behind the latest observed audit timestamp emit constant
drop reasons and process-local counters without input text. Partial attributed
paths survive alongside the loss marker. Audit timestamp plus
serial correlates SYSCALL/PATH/CWD records within a host boot; journal cursors give
each emitted record a stable archive/search ID. Replay is deduplicated at query
and export time. Correlation eviction is reported, not silently treated as
complete reconstruction.

Minute watch reconciliation removes obsolete rules belonging to the reserved
`nixcfg_*` categories and preserves unrelated audit rules. Removal failures and
remaining stale rules make watch status incomplete; narrowing configured paths
must narrow the active kernel scope as well.

## Shared delivery and retention

The existing [security-log archive](security-log-archive.md) remains the only
journal reader and off-host uploader. Host records use the same bounded spool,
durable cursor, independent remote/local receipts, read-back and disk checkpoint.
The opt-in search database indexes host records as `source=host`, while request
queries continue selecting `source=traefik event=http_access`.

Localhost access requires credentials. A vmauth gateway on the configured search
port authorizes reader and indexer roles separately; VictoriaLogs uses a different
backend port and an independent backend password, so direct access cannot bypass
the gateway. Grafana, Prometheus and root exports use the reader credential.
Both connections use a generated, per-host TLS certificate pinned by clients,
so an unprivileged replacement listener cannot collect their passwords.
Gateway diagnostics, reload and profiling require an independent root-only
administrative credential; neither client role can access them.
Only the indexer can insert evidence and create/delete its checkpoint snapshots;
neither client role can delete logs. Prometheus uses `/logs/metrics` through the
gateway. The backend credential is confined to the database and gateway units.

The credential initialization unit creates per-host random passwords under
`/var/lib/service-access-logs-auth`, outside the Nix store. Reader access is
limited to the Grafana/Prometheus group; the indexer password is restricted to
the archive queue group and root. Export reads the protected reader file. These
credentials do not authenticate the source against a compromised root account.
The per-host certificate is valid for ten years. Renew it under root control
before expiry and restart the database, gateway and consuming services together.
Include the gateway's additional CPU/RAM in capacity acceptance and test that an
ordinary local user cannot read credential files, query history or insert rows.

The collector seals critical host records separately from ordinary requests and
watermarks. It commits the previous journal cursor with the critical tier and
advances to the new cursor only after the ordinary tier is durable. Interruption
between seals causes safe stable-ID replay. The uploader creates separate
restic snapshots, marking critical ones `critical-host-v1`; local queue cleanup
still needs both consumers. Legacy mixed segments without a tier header take
the conservative critical tier under every configured policy, including a
non-365-day ordinary policy. Their
co-located older HTTP records may consequently remain longer.

Both delivery paths reserve the newest pending segment of each tier before
processing bounded backlog. Search retains its durable round-robin retry cursor.
An upload heartbeat is withheld if critical evidence collected during that upload
has not been acknowledged; an ordinary watermark cannot hide that gap.

`retentionDays` controls searchable and ordinary archive history;
`criticalRetentionDays` controls the critical archive floor and cannot be shorter.
Both source hosts are prepared for 365/730. Manual administration uses the same
policy for the repository being administered. Snapshot eligibility is recomputed
before deletion; a preview made with a shorter critical retention is rejected.
Snapshots are not thinned. Retention is measured from snapshot creation, so
delayed uploads may preserve older event times longer.

At two-minute uploads there can be 262,800 snapshots/year **per tier**: up to
525,600 new snapshots/year and 788,400 retained snapshots at the 365/730 policy.
Include snapshot/index/cache overhead, 730 days of critical payload, 365 days of
ordinary payload and local searchable indexes in capacity estimates. Measure a
representative seven-day workload on both hosts with the archive `size` command,
then apply the existing 25% allowance/20% free-quota rule and 72-hour spool target.
Disk caps may shorten searchable history: do not fit the year by silently reducing
retention. No new monthly service cost is provisioned; capacity/cost remains
unknown until the existing destination is measured. Present any paid expansion
with its monthly cost and benefit before purchase.

## Custody on both hosts

Each collecting host needs its **own** provisioned repository, pinned ID,
password, restricted upload identity and independent heartbeat. Blizzard uses
`blizzard-security-logs`; Snowfall is prepared for `snowfall-security-logs`.
The module never initializes repositories or installs remote authorized keys.
Existing provider append-only, overwrite/delete denial, host-key, isolation,
external notification and recovery-bundle tests still apply to each repository.

Snowfall may administer Blizzard's repository while uploading its own only with
separate remote account authority. Set `admin.sshTarget` to the Blizzard account
and the collection `sshTarget` to an independently confined account for Snowfall.
Different repository IDs, passwords or SSH keys on the same unrestricted SFTP
account do not prevent sibling repository deletion. The module rejects that
shared-account combination, administration of the local host's evidence, and
administration of the same repository it uploads to. Provider acceptance must
prove that each admin identity cannot read, overwrite or delete the other
account's repository. Keep Snowfall's own archive
administration credential in an independent trusted recovery environment.
Administrative restic cache files use `/var/cache/security-log-archive-admin`,
separate from the uploader's cache and staging ownership.
Snowfall's existing Blizzard admin password secret remains
`security-log-archive/password`; its own upload password uses
`security-log-archive/snowfall-password`. No secret values are introduced here.
This separation does not protect Blizzard from a compromised Snowfall holding
Blizzard's admin key. Provider snapshots/recovery custody must address that
explicitly; local hashes do not provide post-compromise authenticity.

## Search, alerts and operational acceptance

The staged **Host Access Audit** dashboard provides UTC daily evidence counts and
chronological detail. Counts are deduplicated journal records, not unique logins:
PAM, SSH and correlated PATH records can describe one operation. Display limits
and account/host filter scope are explicit. Complete paged export uses:

```bash
security-log-archive --config /path/to/public-client-config.json search-export \
  --kind host --since 2026-12-16T00:00:00Z --until 2026-12-17T00:00:00Z \
  --target /secure/recovery/host-events.jsonl
```

The existing archive alerts cover cursor gaps, parser loss, stale collection,
independent delivery delays and full buffers. New rules cover missing/incomplete
audit health, failed/stale watch reconciliation, kernel loss and dispatcher
overflow/suspension. Numeric health is durably sealed and survives spool
recovery. A zero kernel loss count is not proof that this specific plugin or the
complete pipeline delivered a marked event. Alerts must be exercised through
actual notification routing, alongside the independent external heartbeat.

Public checks cover parser privacy/identity/correlation, tier interruption,
retention boundaries, native NixOS option contracts and disabled defaults.
The real VictoriaLogs/restic fixture verifies replay deduplication, dashboard
queries, durable search after SIGKILL, paged chronological export, tier-separated
snapshot contents and independent restore. A disposable kernel VM fixture
additionally exercises native audit watches, rotation/recreation, PAM session
records, rule reconciliation and zero-loss numeric status. KVM execution and
full private-input host evaluation remain separate from these source checks.

Before a separately authorized activation:

1. Measure both hosts' capacity and raw-log readership/limits; provision and
   verify independent custody for each repository. Set recorded repository IDs
   and explicit search disk budgets. Keep services disabled until these pass.
1. Exercise harmless successful/failed OpenSSH, scanner, Tailscale, graphical/TTY
   logins and a benign privilege transition. Modify only a disposable watched
   test file; never modify live wtmp for testing. Correlate synchronized UTC
   journal, boot/session and original audit IDs.
1. Verify append, truncate, permission changes, rename/recreate and a NixOS-style
   symlink replacement on disposable paths. Record missing/unsupported source
   paths and PAM/Tailscale schema gaps.
1. Retrieve each marked event in search and independently restore its archive.
   Exercise collector restart/replay, local/destination outages, journal cursor
   loss, parser/audit loss, full buffers and stale/missing heartbeats. Preserve
   original loss evidence and verify notification recovery.
1. Verify Grafana authorization/rendering and export, actual oldest searchable
   history and remote retention/capacity. Configuration alone is not acceptance.

Source references: [audit rule semantics](https://man7.org/linux/man-pages/man7/audit.rules.7.html),
[journald limits](https://www.freedesktop.org/software/systemd/man/latest/journald.conf.html),
[Tailscale daemon log source](https://github.com/tailscale/tailscale/blob/main/ssh/tailssh/tailssh.go),
[Linux x86 syscall tables](https://github.com/torvalds/linux/tree/master/arch/x86/entry/syscalls).

## Local verification, 2026-12-16

- The public `host-access-audit` Nix check passed 20 focused tests and the real
  VictoriaLogs/restic replay, persistence, export and recovery fixture.
- The archive check passed its archive/request units, real protocol/recovery,
  VictoriaLogs durability/backlog, dashboard-frame and ten-rule alert fixtures.
- Execution projection regressions and all 48 CI-control tests passed. Changed
  Nix/Python files passed formatting, Statix/Ruff and whitespace checks.
- Snowfall and Blizzard system toplevel derivations evaluated from a clean
  source snapshot using cached inputs. No host closure was built or activated.
- The disposable kernel VM derivation evaluated; its VM was not executed
  locally because `/dev/kvm` is unavailable. Native kernel capture and live
  provider/host acceptance therefore remain unverified.
