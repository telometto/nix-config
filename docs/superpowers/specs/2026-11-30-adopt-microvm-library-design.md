# Adopt the published MicroVM library

Use the published `telometto/nix-microvms` flake as nix-config's required guest
constructor and infrastructure implementation. The user accepted the standalone
Actual smoke test, including shutdown/restart persistence, and approved a
follow-up PR for integration and removal of duplicated guest setup.

## Approach

Pin the tested public revision in the lockfile, following this deployment's
nixpkgs, upstream MicroVM and formatter inputs. Keep a thin local infrastructure
adapter to supply registry/network policy. Replace equivalent service state and
baseline setup with library profiles and explicit native overrides. Remove the
legacy implementation and optional-constructor branch.

Adopting only the constructor would leave unnecessary duplication. Replacing
all custom workloads with stock profiles would change deployment behavior:
Quadlet browser guests, custom torrent/Usenet units, staged services, and shared
storage/backup manifests still need their local composition. Preserve those
compositions and use the common library infrastructure underneath them.

## Compatibility requirements

- Preserve guest names, registry allocations, TAP names, routes and publication.
- Preserve every existing disk filename, size and mount point, including
  `/persist` and its SSH host keys. Do not introduce a separate SSH disk.
- Preserve service users, groups, flags, ports, credentials and startup ordering.
- Keep secrets declarations, host paths, storage manifests, monitoring and backups
  in nix-config. Do not open private payloads or activate any host configuration.
- Only enable service profiles whose defaults can be made equivalent with clear
  deployment overrides. Keep host service modules used outside the guests.

## Validation

Use real public NixOS/MicroVM evaluation for infrastructure and representative
migrated guests, with synthetic public fixture values. Pin storage, networking,
service and SSH contracts in checks, including dedicated and VPN-routed guests.
Register the public checks in the root flake. Run static checks locally and use
current private CI for complete guest and host evaluation. Open a stacked PR on
the existing preparation branch; production deployment remains a separate action.
