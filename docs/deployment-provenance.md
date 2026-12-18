# Deployment and container provenance (R-09)

Status: source implementation prepared, 2026-12-05. Runtime image acceptance
and a real deployment record remain unverified. R-12 consumes this contract;
no deployment is required to review or test it.

[R-12 preparation](controlled-deployment.md) now consumes this contract with a
pinned deployment declaration, explicit CI checks and a target-free prepared
record command. It does not establish successful deployment or recovery.

## Deployment record version 1

The canonical [JSON schema](../lib/deployment-record.schema.json) defines a
redacted, immutable record for each attempt. The [example](examples/deployment-record.json)
is deliberately synthetic and has result `prepared`. Unknown observations are
`null` or empty lists, never inferred from evaluation or a successful build.

The record captures the clean source revision and SHA-256 of `flake.lock`,
deployer host/tool/version/closure, intended NixOS closure and OCI digests,
observed current/booted systems and generation, controller/approval and attempt
interval, output attribute, expected/observed guest runners, observed container
manifest/platform identities, timestamped health results with phase, vantage
and thresholds,
retained rollback generation/root/boot entry, and checksummed evidence paths.
The lock hash identifies the complete input graph, including private input
identities, without copying private configuration or credentials.

`success` requires pinned tooling, exact-revision evaluation/build/CI evidence,
observations for the target matching the intended closure, passing post-health
checks, a retention deadline and a verified retained rollback. `rolled-back`
requires a completion time, recovered closure and generation, a passing rollback
result and health check, a trigger and a checksum for recovery evidence. Use
`failed` for incomplete or unsuccessful recovery.
Schema validation verifies shape and completeness;
it cannot prove a probe ran, a GC root exists, or recovery works. R-12 must
collect that evidence on its disposable target before a controlled cutover.
`failed` and `rolled-back` preserve failed attempts rather than overwriting a
previous successful receipt. Booted and current systems may differ; record
both. Configuration rollback never implies stateful data downgrade safety.

Validate an already-redacted receipt with `deployment-record receipt.json`
from `packages.x86_64-linux.deployment-record`. `-` reads stdin. The command
only validates; it does not contact hosts or activate configurations. Errors
report schema paths and validator keywords instead of rejected values.

Keep records and approved evidence outside the public source tree, in an
operator-owned evidence directory with restricted permissions. Store artifact
checksums and relative paths, not environment dumps, secrets, HTTP bodies,
raw journal output, private URLs, email addresses, or deployment command lines.
Review evidence separately before publishing. R-02 can supply independent
retention later; its provider provisioning does not block this schema.

## OCI inventory and updates

[oci-images.json](../lib/oci-images.json) records anonymous public manifest
identities and their resolution dates. The response bytes were SHA-256 checked
against the registry content-digest header. An index digest preserves its
platform manifests; it is distinct from a platform-specific image ID.
[oci-images.nix](../lib/oci-images.nix) constructs digest-qualified references.
Tags are metadata, never the runtime identity. No image was started for this
change. Digest pinning establishes identity, not availability or vulnerability
acceptance, and does not identify bytes already running on a host.

Coverage includes both browsers, standalone Ollama/Subgen/Immich ML/Nominatim,
all four subtitle-pod images and all nine generated Trigger Compose services.
The existing CPU/ROCm/AMD/CUDA selection is preserved. Kaizer selects its Immich
ML digest using the Immich VM's configured server version. Add matching CPU
and CUDA pins when updating the server. An unknown version fails with a
request for a reviewed pin. Explicit image
overrides and both receipt image fields require an explicit registry, repository
path and `@sha256:` digest. Use a dotted registry name, a registry host with a
port, or `localhost`; short names such as `redis@sha256:…` and namespace-only
names such as `library/redis@sha256:…` are rejected. For Docker Hub's official
images, use `docker.io/library/<image>@sha256:<digest>`.
An optional tag before the digest can be recorded verbatim. The digest remains
the image identity. Configuration options and receipts share the canonical
schema's image-reference pattern through [oci-image-reference.nix](../lib/oci-image-reference.nix).
Trigger retains its tag selectors for
known manifest mappings and exposes a complete digest-qualified `images` map
for a reviewed override. Its supervisor-created workload images and private
registry contents require their own build/deployment receipts; they are not
covered by pinning the nine platform services.

For an image update, resolve the intended public tag to a manifest or index,
verify its digest and supported target platforms, review release/security
notes, update the JSON metadata and relevant version mapping together, then
build/test the consuming configuration. Review Trigger migration compatibility
especially carefully: its existing ClickHouse `latest` selector is retained
as a pinned identity, not accepted as compatible. Nominatim/database changes
need their documented migration and data recovery plan. Record resulting
runtime image digests only after an approved deployment and health checks.

## Remaining acceptance

| Gate | Owner / evidence |
| --- | --- |
| Source schema, negative fixtures, immutable defaults | Public `deployment-provenance` check and PR review |
| All actual configured overrides evaluate | Private-input-capable CI; local checks never read private inputs |
| Image startup, platform and migration compatibility | Disposable workload tests before deployment |
| Source/lock/deployer/current/booted receipt capture | R-12 disposable deployment workflow |
| Failed health, retained rollback across GC, console recovery | R-12 operator acceptance; no live change authorized here |
