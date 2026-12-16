# R-02 execution telemetry preparation

The approved [host access audit](host-access-audit.md) uses a separate native
audit plugin for authentication and targeted file metadata. It reuses this
package's numeric status reader without enabling execution rules. The execution
capture opt-in described below remains disabled and independently scoped.

The collector is implemented for review and **disabled on every host**. It has
not observed this machine or a production host. Enabling it requires a separate
reviewed host change after the decisions and acceptance below. R-02 remains In
progress; HTTP acceptance and offsite provisioning are independent open gates.

## Coverage and privacy decision

`sys.security.executionAudit.enable` defaults to false. When enabled, the module
requires an explicit `scope` and `rawArgumentsAccepted = true`:

| Scope | Coverage | Important omission |
| --- | --- | --- |
| `all` | `execve` and `execveat`, including service accounts without a login audit ID | Interpreters' internal actions, containers/guests on other kernels and activity before rules load |
| `interactive` | Login audit IDs >=1000 and root login audit ID 0 | Services with an unset login audit ID; this cannot establish web-service execution coverage |

Both native b64 and x86-64 compatibility b32 rules are generated. The audit key
`nixconfig_exec` must remain reserved for these execution rules. Other audit
rules are preserved. This is host-kernel capture; MicroVMs require their own
separately approved collector. An interpreted script's executable can be its
interpreter; metadata does not reconstruct the script or complete command.

**Kernel audit records contain arguments.** EXECVE/PROCTITLE records can include
passwords, tokens and personal data supplied on command lines. Raw records can
remain in `/var/log/audit` and the system journal's audit transport even though
this collector discards them. This patch does not globally suppress audit
message types, disable journald audit reception or sanitize other log readers.
The opt-in acknowledgement must follow an operator decision on coverage, who
may read raw logs, local audit/journal retention and capacity. The proposed raw
audit rotation is five 32-MiB files; actual native rotation, existing overrides,
journal settings and resulting retention still need measurement. There is no
claim of time-based raw retention or disk-full immunity.

## Metadata path

The native auditd string dispatcher sends records to the bounded Python filter.
Only SYSCALL records with the reserved key become execution JSON. Fields are
timestamp/serial, architecture/syscall ID, success/exit, PID/parent, user/effective
user/login audit ID/session and executable path. No argument registers, EXECVE,
PROCTITLE, command name, working directory or raw record is copied. Paths and
numeric identities remain sensitive metadata.

Executable paths normally use UTF-8 text in `exe`. Paths that cannot be decoded
as UTF-8 or contain a character below U+0020 instead use `exe_hex`, the lowercase
hex encoding of the exact pathname bytes. Consumers must accept either field;
PID/user/serial attribution is retained in both cases. Paths remain bounded
to 4096 bytes, and the archive preserves up to 8192 hex digits without truncation.
Non-absolute paths, NUL bytes and oversized paths remain malformed input.

The filter processes at most 64 KiB per line, drains an oversized record before
resuming, and emits only a constant drop reason and cumulative process-local
drop count for malformed/oversized records. It never prints the input on an
error. Counts restart with the plugin; journal boot identity and timestamps are
needed to interpret them. It does not reconstruct multi-record audit events.

`systemd-cat` publishes the JSON with identifier `execution-audit` from
`auditd.service`. Blizzard's existing Alloy configuration adds these metadata
and status streams only when the opt-in is enabled. Its local VictoriaLogs
retention remains 90 days/10 GiB and is shared with security events. This is not
offsite retention.

The append-only archive selects the trusted unit/identifier pair and applies a
second field allowlist. Arbitrary JSON properties and raw messages cannot pass
through. Its existing sealed segments, durable cursor, verified remote manifest
and independent recovery protocol are reused. **Both archive host roles remain
disabled**; metadata selection alone does not establish durable delivery.

## Loss visibility and limits

Once enabled, auditd writes its periodic state report every 60 seconds. A
separate minute timer reads numeric `auditctl -s` status and selected dispatcher
state fields: kernel lost/backlog/limit/enabled/daemon PID/rate, plugin queue
depth/size, active plugin count, overflow and suspension. The state reader
rejects links, nonregular/oversized files and reports older than 180 seconds.
Missing or unparseable status emits `status_complete=0`, never an invented zero
loss count. No audit events, rules or arbitrary diagnostics enter this stream.

The first disposable all-scope boot passed real execution capture and numeric
status but exposed dispatcher overflow at auditd's native queue depth 2000.
The module now declares a provisional `dispatcherQueueDepth=8192` and reports
the native maximum queue depth used as `dispatcher_peak`, so sizing can use
observed peaks instead of a quiet current depth. The fixture still requires
zero kernel/dispatcher loss and checks the configured queue and peak; this is
not a waiver of the failure. This budget is bounded and remains subject to
host/guest memory and workload measurement before enablement.

The pinned native audit package must support `report_interval` (audit >=4.0.5).
The [upstream dispatcher state contract](https://github.com/linux-audit/audit-userspace/blob/master/audisp/queue.c)
and [auditctl status interface](https://github.com/linux-audit/audit-userspace/blob/master/docs/auditctl.8)
explain the queue and kernel counters. Dispatcher overflow is a sticky boolean,
not an exact count or a timestamp for each dropped record. An active-plugin
count does not identify this plugin or prove delivery to journald. Kernel loss,
dispatcher loss, parser drops and archive gaps are separate failure boundaries.

There is no end-to-end completeness or source authenticity guarantee. A blocked
plugin, dead `systemd-cat`, journal rate limit/rotation, exhausted disk or
compromised root can remove evidence. Neither a zero kernel counter nor a fresh
status sample proves that a marked execution reached independent storage.
Production alert routing and an expected marked-record heartbeat remain
acceptance work; this preparation does not claim that operators are paged for
every loss boundary.

## Validation and remaining acceptance

Public synthetic tests exercise service-account and failed executions,
lossless executable encoding, argument exclusion, unrelated audit keys,
malformed UTF-8 records, oversized records followed by recovery, stale/unsupported
state, dispatcher overflow and archive sanitization/trusted-source selection.
Native NixOS module
evaluation checks disabled behavior, explicit decisions, architecture/scope
rules, periodic status and bounded raw rotation. Existing archive failure tests
remain applicable. These checks do not execute auditctl or read real audit data.

The disposable `execution-audit-runtime` VM fixture additionally uses its own
kernel, native auditd dispatcher, service-user execve/execveat and real status
report to check journal attribution and argument exclusion. Its system and
driver build and Python type/lint checks pass locally. On 2026-12-05, source
revision `b38981921f5cd22a97db65215b62c111f57d1869` passed the disposable
kernel fixture and all remaining CI workflows
([Flake Check](https://github.com/telometto/nix-config/actions/runs/47468720374)),
including the configured queue/peak and zero kernel/dispatcher loss assertions.
The reported dispatcher peak was 2192 entries against the 8192-entry limit,
with `kernel_lost=0` and `dispatcher_overflow=0`.
This is synthetic CI evidence, not workload sizing or a live acceptance record.
The VM has not run locally because `/dev/kvm` is unavailable.

The extended public fixture also stops only the disposable audit daemon's
plugin descendants, bounds synthetic execution pressure, and requires a reported
dispatcher overflow followed by delivery of a previously unused executable
after resumption. A separate bounded rate-limit fault must increase the native
kernel lost counter, restore the previous rate limit in cleanup, and deliver a
second previously unused executable without resetting the loss evidence.
Another bounded case pauses only the marked guest's daemon, temporarily uses a
small kernel backlog with zero backlog waiting, and requires a further native
loss increase. Cleanup resumes that same daemon and restores both previous
kernel settings; a third unique executable must reach the journal afterward.
Cleanup resumes saved processes even on test failure and
checks process start identity before signalling. Normal-boot zero-loss
assertions remain required before fault injection. Separate fresh-but-unsupported,
stale and missing synthetic dispatcher files must retain native kernel status
while reporting incomplete coverage without invented dispatcher zeros.
On 2026-12-05, source revision
`754533262f43ca48f4391b4018b63dc1a9f34bfb` passed these expanded fault cases and
the full [Flake Check](https://github.com/telometto/nix-config/actions/runs/47476871586)
in KVM CI. Normal capture/redaction and zero-loss assertions passed before
deliberate plugin, rate-limit and backlog faults. All three recovery executables
reached the normalized journal, loss evidence survived cleanup, and unusable
dispatcher state remained explicitly incomplete. The public system/driver
builds and type/lint checks also pass locally. This is synthetic fault visibility
evidence, not a production capacity or zero-loss guarantee.

Before a separately authorized deployment:

1. Choose host/guest coverage and raw-argument privacy/readership/retention.
   Check loaded rules, including any earlier `never,task` exclusion, both syscall
   variants, login and service IDs, native/compatibility architectures and boot
   ordering on a disposable target.
1. Measure raw audit, journal, normalized event and archive volume under real
   workload. Recheck the shared local retention, 20-GiB archive spool, 72-hour
   outage target, remote annual quota and upload time budgets. No current budget
   is assumed sufficient for execution capture.
1. Prove dispatcher process identity, journald unit attribution, status freshness
   and complete counters. Inject kernel/backlog pressure, plugin backpressure
   and restart, malformed input, journal loss, archive outage and reboot. Wire
   and exercise alerts for missing/incomplete status, loss and marked-record
   absence; retain the original failure evidence.
1. Meet [archive provisioning and independent recovery gates](security-log-archive.md),
   then retrieve synthetic marked executions independently within five minutes.
   Finish the separate [HTTP attribution/remediation checks](crowdsec-http-detection.md).
1. Pass the recorded coverage, exclusions and observed failure evidence to R-13.

Operator decisions for `codex/r02-execution-audit-preparation`: all versus
interactive scope and which kernels; raw argument readership/retention;
measured capacity allowance; provider restrictions/recovery/notification owner;
and an authorized disposable/live acceptance window. No values, provider
operations or actual host observations were requested or performed here.
