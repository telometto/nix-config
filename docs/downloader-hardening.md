# R-13 downloader sandbox and authority inventory

This is the first bounded R-13 implementation slice. The two custom qBittorrent
and SABnzbd units now declare a shared systemd sandbox, enabled by default when
the service is enabled. Their existing guest state and `/data` media paths,
users/groups, `UMask=002`, commands, ports and WireGuard routes are preserved.
No configuration was activated. R-13 remains In progress; broad host policy,
runtime compatibility and operational acceptance are not closed.

## Service contract

The [shared helper](../lib/downloader-service-sandbox.nix) removes ambient and
bounding capabilities, enables NoNewPrivileges, read-only system/home mounts,
private temporary/device views, and kernel/module/log/control-group protections.
Set-ID creation, realtime scheduling and new namespaces are restricted. UNIX,
IPv4, IPv6 and netlink sockets remain available; libtorrent needs netlink for
interface enumeration. This does not create a network namespace, change VPN
routes or claim egress isolation.

Each service may write its configured `dataDir` and explicit
`sandbox.extraReadWritePaths`. Production guest declarations add the existing
`mediaStorage.guestPath=/data`; they do not add another share or host path.
Owning mount units are required before service startup. Paths must exist; the
option does not create directories, change ownership, grant NFS access or copy
data. ProtectHome is read-only, so a deliberately selected state path below a
home can be granted through the explicit writable path without making every
home writable.

All consumers must declare any additional save, incomplete, complete, watch or
postprocessing work directories before deployment. In particular, a SABnzbd
configFile outside dataDir is readable subject to ordinary permissions, but its
parent is not automatically made writable. Atomic config rewrites elsewhere
need a narrow explicit writable directory. Do not grant `/`, whole `/etc` or
unrelated homes just to silence a failure. State ownership stays private; new
shared media keeps the existing users-group behavior.

`sandbox.enable=false` is an explicit compatibility escape, not a recommended
default. Record the exact helper/path/privilege requirement and a narrower
replacement control when using it. Helpers requiring setuid, capabilities,
external shared `/tmp`, device access or namespace creation need review.
Memory W+X denial, syscall allowlists and AppArmor attachment are not added by
this slice because their application/helper compatibility is not established.

## Authority and exception inventory

These are source declarations, not observations of deployed credentials,
membership, process labels or working recovery. No private key, credential,
password/hash, private input or actual service config was inspected.

| Principal or boundary | Declared authority | Retained requirement / open evidence |
| --- | --- | --- |
| Physical-host human owner | Key-only OpenSSH, no root login/X11; wheel and normal sudo | Preserve accepted passworded human sudo and LAN/manual/console recovery. Name required agent/TCP/stream-local tunnels before changing forwarding policy; R-07 owns sources |
| Nix daemon trust | `root` and `@wheel` are explicitly trusted | Accepted root-equivalent Nix authority stays. Native allowed-users/sandbox/build-user settings and actual effective access still need recording; absent local settings are not proof of disabled sandboxing |
| Blizzard → Snowfall builder | Removed from the host declarations, including Snowfall's Nix SSH build service | Verify rollout on both hosts and check for any remaining builder key authorization before declaring access retired. Source removal alone cannot confirm live revocation |
| Guest administrator | Public library supplies admin, public-key login and wheel; passworded-sudo defaults | A policy value does not prove a usable password/recovery mechanism. Verify the intended normal private provisioning path without publishing credentials |
| Firefly/importer guests | Explicit passwordless-wheel overrides | Existing exceptions remain; owner, necessity and recovery mechanism need acceptance before any tightening |
| Sandfly account | Dedicated source-restricted listener and unrestricted passwordless sudo | Existing reviewed root-equivalent scanning exception stays. Tailnet policy readiness flag does not prove live ACL correctness |
| Host/guest Nix store | Current library owns the read-only store share; public guest checks assert it | Preserve one read-only store share and guest overlay boundaries. The draft's old constructor/store guard cannot be pasted over the current library adapter |
| qBittorrent/SABnzbd | Dedicated service identities; shared-media users group | This slice restricts system/privilege access while explicitly retaining state/media writes. It does not authorize other files, devices, providers or network peers |
| AppArmor | Host/guest enablement and named policies exist | The named host default-systemd profile is not evidence that all services are attached. Record loaded profiles and process labels before claiming coverage; this slice does not attach one |

Owners are [SSH hardening](../modules/security/ssh-hardening.nix),
[Nix policy](../modules/core/nix.nix), [host security](../modules/core/security.nix),
[Blizzard](../hosts/blizzard/blizzard.nix) and [Snowfall](../hosts/snowfall/snowfall.nix),
[guest baseline](../vms/base.nix), [library adapter](../vms/mkMicrovmConfig.nix),
[Firefly](../vms/firefly.nix), [importer](../vms/firefly-importer.nix) and
[Sandfly](../modules/security/sandfly-target.nix). Reconciliation of
[draft #7228](https://github.com/telometto/nix-config/pull/7228) retains the current
adapter and accepted authority. The host changes remove the builder declaration
independently of that draft. Auto-upgrade disablement remains behind R-12 cutover.

## Validation and remaining acceptance

Public native-module contracts check both effective service configurations,
explicit state/media writes, mount ordering, retained media identity/mode,
network families/routing, no new port openings and the compatibility escape.
Private-capable CI additionally checks the actual owning guest configurations
and read-only store shares.

The disposable kernel fixture starts the real packaged downloaders using
synthetic first-run config and no external network interfaces. Each actual
unit's preStart checks NoNewPrivileges/capabilities, blocks a world-writable
path outside its allowlist, hides host temporary/device markers, prevents
setuid escalation and runs a child postprocessing write/rename in shared data.
An unsandboxed control proves the path and setuid behavior work outside the
unit. Local application version APIs and service restart are exercised in the
fixture; no torrent/Usenet provider or real media is used. Its system/driver
build and Python type/lint checks are local evidence. On 2026-12-05, source
revision `0942332633ff3d08d0eba23925bf87aeca5ac215` passed the full disposable
fixture and all other CI workflows
([Flake Check](https://github.com/telometto/nix-config/actions/runs/47473360993)).
Both actual application version APIs responded before and after restart, with
the sandbox/privilege and shared-write controls retained. The fixture has not
run locally because `/dev/kvm` is unavailable.

Before controlled rollout, inspect effective units and process labels, confirm
all real save/config/helper paths through the normal approved private workflow,
then exercise qBittorrent state/resume/alternative UI and SABnzbd repair/unpack/
postprocessing, group permissions, actual virtiofs/NFS semantics and VPN routing
on disposable data. The marker/child test is not a full download workflow.
Collect denied-operation and loss evidence through R-02 and apply R-07's access
contract. R-12's source/health/rollback/console acceptance precedes deployment.

Questions for `codex/r13-downloader-service-hardening`: any additional real
write/helper/device/privilege needs, required operator SSH tunnels, confirmation
of builder access retirement, and the owner/recovery mechanism for existing guest
sudo exceptions. These remain soft policy gates; no access policy was changed
to guess the answer.
