# Matrix–WhatsApp bridge

> Status: production source explicitly enables the bridge. The reusable module
> defaults to false; that default does not describe the production output.
> Deployment, private provisioning and runtime/login acceptance remain unverified.
> Matrix backup/restore is optional under R-04. This does not authorize a deployment, a
> WhatsApp login, or a change to `nix-secrets`.
>
> Last reviewed: 2026-12-05

This document describes the source-enabled, operationally unverified addition of
[`mautrix-whatsapp`](https://github.com/mautrix/whatsapp) to the Matrix
deployment. The bridge is a separate Go process that connects
WhatsApp Web to Matrix through the Matrix Application Service API; it is not a
Synapse plugin or a MAS component.

## Placement decision

Run the first deployment inside the existing `matrix-synapse-vm`. A dedicated
VM is not required by the bridge and would add a second workload boundary,
network-policy edge, registration-file handoff, backup target, and service
lifecycle to the initial rollout.

The same-VM placement is appropriate because:

- Synapse, MAS, Nginx, and PostgreSQL already share this guest.
- The bridge can call Synapse through `http://127.0.0.1:8008` and expose its
  appservice listener only on `127.0.0.1`, so no new MicroVM port or lateral
  network exception is needed.
- The generated appservice registration can remain guest-local and be read by
  Synapse without copying tokens between VMs.
- The bridge does not need a public HTTP route for normal WhatsApp message
  bridging. The bridge initiates its external WhatsApp connections.

This does not mean that the bridge should share Synapse's data or database. It
should remain a separately managed systemd service with its own persistent
state, database, secrets, permissions, and backup/restore checklist.

The same-VM arrangement is service-level containment, not a separate network
namespace. The bridge keeps the loopback connections required by Synapse and
PostgreSQL, while its systemd unit denies private, link-local, and CGNAT
destinations. This is defense in depth rather than a namespace boundary, and
the live gate must verify the effective systemd egress filter on the target
kernel. If the bridge becomes a less-trusted or multi-user workload, the
dedicated-VM split below is the stronger isolation boundary.

A dedicated VM becomes reasonable later if the bridge is opened to many users,
needs independent resource/restart isolation, or is deliberately treated as a
less-trusted workload. That split would require a new VM registry allocation,
an explicit Matrix-to-bridge network-policy edge, a protected appservice
registration-file delivery path, and a separate backup/restore design. It
would still not require public publication of the bridge port.

## Current repository boundary

The current Matrix workload is already a single, dedicated MicroVM. The
WhatsApp integration is an opt-in addition to that VM:

| Boundary | Current contract |
| --- | --- |
| Guest | `matrix-synapse-vm`, registry address `10.100.0.60`, 4096 MiB RAM, 4 vCPU |
| Public service | Nginx listens on guest TCP `11060`; Blizzard publishes `matrix.<domain>` through Cloudflare Tunnel and Traefik |
| Internal services | Synapse listens on loopback TCP `8008`; MAS listens on loopback; Nginx is the only guest-network listener |
| Host exposure | No raw host TCP `11060` forward; the guest firewall accepts the Matrix service only from Blizzard's MicroVM gateway |
| Persistent state | Separate images for Synapse, PostgreSQL, and MAS, plus the guest `/persist` volume; enabling the bridge adds `mautrix-whatsapp-state.img` |

The source of truth for these contracts is the Matrix VM composition in
[`vms/matrix-synapse.nix`](../vms/matrix-synapse.nix), the bridge module in
[`vms/matrix-whatsapp.nix`](../vms/matrix-whatsapp.nix), the storage contract in
[`vms/matrix-storage.nix`](../vms/matrix-storage.nix), the
[`matrix-synapse` registry entry](../vms/vm-registry.nix), and the [Matrix
section of the MicroVM reference](../vms/README.md#matrix-network-and-authentication-boundary).

## Integration contract

The implementation should preserve the following boundaries.

### Application Service API

The bridge needs a generated `registration.yaml` file. Synapse must include
that file under `app_service_config_files`, and both Synapse and the bridge
must be restarted when the registration changes. The bridge is launched with
the generated file as its `--registration` input, while Synapse reads the same
file through a dedicated read-only group. The VM keeps the nixpkgs module's
automatic `registerToSynapse` wiring disabled so Synapse is not added to the
bridge's raw-secret group. The registration gate builds a complete generation
under `/run/matrix-whatsapp-registration/.generation-*` and atomically switches
the `current` symlink only after both the registration and bridge configuration
validate.

For the same-VM design, use a loopback contract similar to:

- bridge to homeserver: `http://127.0.0.1:8008`;
- homeserver to bridge: `http://127.0.0.1:29318`; and
- no Traefik, Cloudflare Tunnel, Nginx, or host port-forward route for the
  bridge listener.

The exact Nix options were checked against the locked nixpkgs input before
implementation. Nixpkgs carries the `services.mautrix-whatsapp` module, which
is used directly rather than replaced with a bespoke long-running service
wrapper. The repository's [`flake.lock`](../flake.lock) is the authoritative
revision, which avoids duplicating a lock hash in this runbook. The module
provides the bridge user/service, state directory,
environment-file substitution, PostgreSQL settings, ffmpeg-headless, and
systemd hardening. Its normal `preStart` can generate a registration after
Synapse has already started, so the VM replaces that hook with a fail-closed
check and uses a separate registration-preparation unit before Synapse.

### End-to-bridge encryption backend

`libolm` is deprecated upstream. The locked `mautrix-whatsapp` package exposes
its pure-Go `goolm` backend as the non-libolm option, so the VM selects it
explicitly with `withGoolm = true`. This avoids falling back to the deprecated
C implementation, but the package still describes goolm as experimental. Keep
the package revision pinned, retain required encryption, and repeat the
encrypted send/receive and restart/restore checks after package updates. Do not
silently switch back to libolm; move to a supported vodozemac-backed bridge
only when `mautrix-whatsapp` provides one.

### Durable state and database

The bridge's linked-device session and crypto state must survive a VM restart.
Keep them in the separate guest state boundary for
`/var/lib/mautrix-whatsapp`; do not place them in the Synapse or MAS state image
without an explicit migration and restore plan. The generated bridge
configuration and registration live under `/run/matrix-whatsapp-registration`
and are recreated from the locked configuration plus SOPS values. Only linked
device and crypto state is kept under `/var/lib/mautrix-whatsapp` so the
secret-bearing rendered configuration is not part of the durable state image.

The bridge database must be separate from both the `matrix-synapse` and `mas`
databases. Reusing the existing PostgreSQL service with a distinct
`mautrix-whatsapp` database is the preferred durable setup. SQLite is an
acceptable small single-user trial if its own state image and restore test are
kept, but it must not be mistaken for a shared Synapse database.

The current source implementation uses the preferred PostgreSQL layout. It
adds `mautrix-whatsapp-state.img` for the bridge's own state and an idempotent
guest-local initializer for the separate `mautrix-whatsapp` role/database. The
bridge connects to PostgreSQL on loopback with SCRAM password authentication,
so the upstream module's `PrivateUsers = true` setting remains enabled. The
database password is SOPS-backed and is not embedded in the generated bridge
configuration; the remaining upstream hardening and new memory/task limits
remain in force.

Matrix offsite backup/restore is optional by operator decision on 2026-10-12
and is not a prerequisite for WhatsApp login. If enabled, include the bridge
state and database in the backup inventory and verify restore behavior.
Document how to re-login when linked-device state is lost.

### Network and media dependencies

The bridge needs outbound access to the WhatsApp Web service and to the local
Synapse listener. It does not need inbound access from WhatsApp or a public
bridge URL for ordinary message bridging. A public `appservice.public_address`
should therefore remain unset unless a later feature specifically requires it.

`ffmpeg` and LottieConverter are needed for animated sticker conversion; the
exact package closure should be verified when the locked Nixpkgs module is
evaluated. Media should continue to use Synapse's media repository and its
existing size/retention policy rather than creating an untracked host path.

### Secrets and permissions

The implementation must keep application-service tokens, the provisioning
secret, any double-puppeting secret, and PostgreSQL credentials out of the
Nix store and repository. Add them to the existing guest-local SOPS pipeline,
with service-specific ownership and systemd ordering like the current Synapse
and MAS secret generators.

Bridge permissions must be explicit. The initial policy should name the
intended Matrix administrator and user(s), avoid granting broad `admin` or
`user` access to `*`, and decide whether relay mode is enabled. Double
puppeting and end-to-bridge encryption should be configured before the first
login if they are part of the desired user experience; upstream notes that
encryption is difficult to retrofit into existing portal rooms.

The source policy disables relay mode and grants `admin` only to
`@telometto:<VARS.domains.public>`, the confirmed Matrix operator identity.
This is intentionally explicit rather than derived from the VM's Unix
username. No other Matrix users are granted bridge access yet. End-to-bridge
encryption is enabled and its pickle key is SOPS-backed; double puppeting
remains deliberately unconfigured until its separate secret and user
experience are approved.

Because this VM delegates authentication to MAS, the encrypted bridge uses
MSC4190 device creation rather than the legacy
`m.login.application_service` login flow. The bridge keeps its homeserver
address on loopback Synapse (`http://127.0.0.1:8008`), and the generated
appservice registration carries the corresponding `io.element.msc4190` flag;
the public Nginx/MAS compatibility listener is not the bridge transport.

The source declares these guest-local SOPS values without containing their
contents: `matrix-whatsapp/appservice_as_token`,
`matrix-whatsapp/appservice_hs_token`,
`matrix-whatsapp/provisioning_shared_secret`,
`matrix-whatsapp/encryption_pickle_key`,
`matrix-whatsapp/public_media_signing_key`, and
`matrix-whatsapp/direct_media_server_key`, plus
`matrix-whatsapp/database_password`. The private `nix-secrets` flake still
needs to be provisioned through its normal review process; this branch does
not change it. The raw bridge secrets are readable only by the bridge account,
the database password is readable by PostgreSQL and the bridge's rendered
environment, and Synapse receives only the generated registration through the
dedicated `matrix-whatsapp-registration` group.

### WhatsApp account lifecycle

Login is performed interactively through the bridge bot with `login qr` or a
phone pairing code. The linked phone is part of the service's availability
boundary: upstream warns that linked devices disconnect if the phone is offline
for more than two weeks. The rollout must also acknowledge WhatsApp account-ban
risk and define logout, re-login, and account-recovery procedures before using
an important account.

## Same VM versus dedicated VM

| Concern | Existing `matrix-synapse-vm` | Dedicated bridge VM |
| --- | --- | --- |
| Appservice transport | Loopback; no new network edge | Matrix must reach a guest-network bridge port |
| Public exposure | None required | None required, but internal TLS/WireGuard or a restricted edge is needed if not using the shared bridge network |
| Isolation | Shares the Matrix guest fault and trust boundary | Independent restart, resource, and filesystem boundary |
| Repository work | Add service/state/database wiring to the Matrix guest | Add registry entry, VM output, host enablement, network policy, backup, and registration delivery |
| Failure impact | Bridge restart or resource pressure can affect Matrix; systemd limits are required | Bridge failure is less likely to affect Synapse, but the new network and backup paths add failure modes |
| Initial recommendation | **Use this for the first rollout** | Reconsider for multi-user or deliberately isolated operation |

## Implementation sequence

1. **Completed prerequisite:** R-03 was closed by operator approval on
   2026-10-12, with the remaining baseline observation waived; see
   [`matrix-hardening-plan.md`](matrix-hardening-plan.md#baseline-closure-decision).
   This bridge remains a new Matrix runtime change, not part of the existing
   baseline or OIDC work.
1. **Complete by source inspection:** evaluate the locked
   `services.mautrix-whatsapp` module and package. The implementation records
   its registration path, data directory, service user, database behavior,
   ffmpeg/LottieConverter closure, and hardening compatibility exception.
1. **Complete in production source; activation unverified:** the Matrix output
   already sets `services.mautrix-whatsapp.enable = true`. Review private
   provisioning and live gates before deploying this output, with a `127.0.0.1:29318`
   listener and a separate
   `/var/lib/mautrix-whatsapp` state image. The port is absent from the host
   registry, MicroVM port forwards, Nginx, Traefik, and Cloudflare routes.
1. **Complete by source wiring:** register the appservice with Synapse through
   the generated guest-local file, provision only the declared SOPS paths, and
   create a distinct PostgreSQL database through a guest-local initializer.
   Private secret values remain outside this repository.
1. **Optional recovery follow-up:** the host now declares an
   encrypted offsite Matrix backup for the stopped-VM image set and the
   [Matrix backup runbook](matrix-backup.md). Verify the repository's forced
   command, run the first backup, and complete the isolated restore if this
   recovery work is pursued under R-04.
1. **Live gate outstanding:** verify service ordering, permissions, listener
   scope, outbound connectivity, and clean restart before interactive login.
1. **Not complete:** after the prior gates, configure double puppeting if
   approved, then perform the interactive QR/pairing login and validate portal
   creation, media, reconnect, logout, and re-login behavior.

### Pre-login registration and recovery procedure

Before any Matrix activation, verify the seven named SOPS declarations through
the normal private provisioning process and confirm the derived Matrix
administrator is intended. No private values were inspected for this review.
The reusable module's default false is explicitly overridden to true in the
production `matrix-synapse-vm` module list in `vms/flake-microvms.nix`:

```nix
{ services.mautrix-whatsapp.enable = true; }
```

This override is already present; do not add a duplicate. Synapse requires
the registration gate while enabled, so missing bridge prerequisites can
prevent Synapse startup on the next deployment. The existing R-03 acceptance
does not prove bridge readiness. If provisioning cannot be completed, the
operator must choose a separate reviewed temporary bridge disablement or
complete provisioning before deploying Matrix; this change chooses neither.

The first enabled boot must show all of these units healthy before any login:

```text
sops-install-secrets.service
postgresql.service
mautrix-whatsapp-stack-reconcile.service
mautrix-whatsapp-stack.target
mautrix-whatsapp-db-init.service
mautrix-whatsapp-registration.service
matrix-synapse.service
mautrix-whatsapp.service
```

The registration file is generated at
`/run/matrix-whatsapp-registration/current/whatsapp-registration.yaml` and the
bridge state is guest-local. A token or database-password rotation must be
treated as a coordinated change: preserve the state-image backup, update the
encrypted SOPS value, allow `sops-install-secrets.service` to re-materialize the
value, and verify `mautrix-whatsapp-stack-reconcile.service`. The coordinator
restarts the stack target, which reruns the database initializer, atomically
switches the complete registration generation, and starts Synapse and the
bridge in order. PostgreSQL recovery re-enters the same target. Do not restart
the registration unit by itself, and do not treat generated `/run` files as the
source of truth or restore them independently.

The operator must also retain a recovery path for an offline phone, explicit
WhatsApp logout, linked-device re-login, and an account-ban or account-recovery
incident. The interactive bridge command is `login qr` (or the documented
phone-pairing flow); it is intentionally not run by Nix activation or this
validation.

## Acceptance gates

### Disposable systemd fixture and its limits

The public `matrix-whatsapp-lifecycle` check boots a disposable NixOS system
with the actual guest module, real PostgreSQL and real-package appservice
registration generation. All credentials and the provider domain are public
synthetic fixtures. Synapse and the running bridge are minimal registration
consumers; the bridge fixture checks PostgreSQL authentication and writes
bridge-owned state. It never connects to WhatsApp or implements Matrix traffic.

The fixture exercises first boot, registration read permissions, missing
environment failure before both consumers, coordinated password/registration
rotation, rejection of invalid database credentials, PostgreSQL restart and
automatic crash recovery (new process and registration), and data persistence
after reboot. A per-invocation marker proves the synthetic bridge passed its
checks; Type=simple activation alone is not fixture readiness.
It preserves the actual unit ordering, registration/database scripts and
service hardening. It does not establish Matrix/MAS protocol compatibility,
linked-device or cryptographic-state recovery, real egress filtering or live
health. Those remain the gates below. Optional offsite restoration stays R-04.

The disposable system/driver build and Python type/lint checks pass locally.
The complete fixture also passed on the KVM CI runner at source revision
`1a1c73954a023c4eb5269c7b18034cb49659d16e` on 2026-12-05
([passing Flake Check](https://github.com/telometto/nix-config/actions/runs/47466823356)).
Independent fault scenarios reset all participants' start-limit histories
between scenarios; production limits and within-scenario recovery are retained.
This covers the synthetic lifecycle, including real PostgreSQL restart/crash
recovery and reboot persistence. It does not establish the live acceptance below.
`/dev/kvm` remains unavailable locally; a driver build alone is not a VM test.

### Appservice tokens and cryptographic recovery

The pinned real-package registration test verifies that generated AS/HS
tokens differ from the input SOPS placeholders. The generator's resulting
tokens are copied into the runtime bridge configuration and the same
registration consumed by Synapse. Updating a SOPS appservice-token value
triggers coordinated regeneration; it does not directly install that literal
value as the active AS/HS token. Treat the runtime config and registration as
one generated pair and never recover them independently.

The encryption pickle key is a different boundary: it protects persisted
cryptographic state. A normal database-password/token rotation test does not
prove that replacing this key preserves existing encrypted state. Retain the
matching original key with recovery material; a restore must pair it with the
appropriate database and bridge state. Do not rotate, delete or reset it as
an ordinary password repair. If the original key is lost, plan and approve
the explicit state-loss, relinking and encrypted-history consequences before
any reset. No key value or recovery bundle is inspected here.

### Operator decisions and live acceptance

| Question | Source / review boundary |
| --- | --- |
| Are the intended production bridge prerequisites already provisioned, or is a separate temporary disablement needed before Matrix's next deployment? | Production enablement is confirmed in source; private/live state was not inspected |
| Which WhatsApp account/phone and intended Matrix administrator may be used for login and recovery acceptance? | No QR/pairing login, provider operation or account action is performed by this change |

The fixture and documentation prepare acceptance; they do not approve these
operator actions. Complete the following checks on an authorized target:

- The bridge binds only on loopback and has no public Traefik, Cloudflare, Nginx,
  or host-forward route.
- Synapse starts with the registration file, and a registration change has a
  clear restart/rollback procedure.
- The opt-in bridge has its own service identity, state image, database, secrets,
  registration-read group, and systemd resource/hardening policy. Its service
  can reach required loopback and public endpoints, but systemd denies private,
  link-local, and CGNAT destinations to limit lateral pivoting; the live test
  must confirm those destinations are actually denied.
- The host/guest MicroVM network policy keeps the existing shared bridge and no
  new lateral peer; every generated guest uses the shared fixed-MAC-to-
  `microvm0` interface contract, and the network checks pass.
- Matrix's existing federation, client, MAS, media-retention, and raw-port
  acceptance checks still pass.
- If optional Matrix backup is pursued, the [runbook](matrix-backup.md) and an
  isolated restore establish recovery of linked-device state. This is not an
  activation gate under the operator's 2026-10-12 decision.
- The operator has documented phone-offline, WhatsApp logout, account-ban, and
  re-login recovery procedures.

Current status: the declarative listener, optional state/database wiring,
registration gate, least-privilege secret paths, permission policy, static
contract test, Matrix backup job, and backup runbook are present. Production
source enables the bridge. The R-03 prerequisite is complete. Private secret
provisioning, live service checks, and interactive login remain incomplete;
repository/restore evidence is an optional R-04 follow-up.

## Upstream references

- [`mautrix/whatsapp`](https://github.com/mautrix/whatsapp) — bridge source and overview
- [Go bridge setup](https://docs.mau.fi/bridges/go/setup.html?bridge=whatsapp) — requirements, appservice generation, and systemd model
- [Initial bridge configuration](https://docs.mau.fi/bridges/general/initial-config.html) — homeserver address, database separation, permissions, encryption, and backfill guidance
- [Registering appservices](https://docs.mau.fi/bridges/general/registering-appservices.html) — Synapse registration contract
- [WhatsApp authentication](https://docs.mau.fi/bridges/go/whatsapp/authentication.html) — QR/pairing, phone availability, logout, and account-risk notes
- [Current mautrix-whatsapp configuration](https://docs.mau.fi/configs/mautrix-whatsapp/latest) — bridge-specific options

## Repository sources reviewed

- [`vms/matrix-synapse.nix`](../vms/matrix-synapse.nix)
- [`vms/matrix-whatsapp.nix`](../vms/matrix-whatsapp.nix)
- [`vms/matrix-storage.nix`](../vms/matrix-storage.nix)
- [`modules/services/matrix-synapse.nix`](../modules/services/matrix-synapse.nix)
- [`modules/services/matrix-authentication-service.nix`](../modules/services/matrix-authentication-service.nix)
- [`vms/vm-registry.nix`](../vms/vm-registry.nix)
- [`vms/mkMicrovmConfig.nix`](../vms/mkMicrovmConfig.nix)
- [`hosts/blizzard/virtualisation/microvms.nix`](../hosts/blizzard/virtualisation/microvms.nix)
- [`hosts/blizzard/security/traefik.nix`](../hosts/blizzard/security/traefik.nix)
- [`hosts/blizzard/services/backup.nix`](../hosts/blizzard/services/backup.nix)
- [`tests/matrix-whatsapp-bridge.nix`](../tests/matrix-whatsapp-bridge.nix)
- [`docs/matrix-backup.md`](matrix-backup.md)
- [`docs/matrix-hardening-plan.md`](matrix-hardening-plan.md)
