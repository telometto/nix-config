# Grafana OIDC configuration preparation (R-06)

Prepared 2026-12-05. `sys.services.grafana.oidc` is service-local and disabled
by default. This source change enables no host's OAuth configuration and
creates no provider client, group, callback registration or runtime secret.
R-06 runtime cutovers remain blocked on the R-05 policy/recovery gate.

## Interface and credential boundary

The [Grafana module](../modules/services/grafana.nix) accepts an exact HTTPS
browser `rootUrl`, explicit `authUrl`, `tokenUrl` and `apiUrl` endpoints copied
from reviewed provider discovery, an instance-specific `clientId`, a runtime
`clientSecretFile`, and a nonempty `allowedGroups` list. The root must match
the module's domain/subpath and end in `/`; its callback is that root followed
by `login/generic_oauth`. Do not invent an Avalanche URL.

For later, separately authorized activation, a synthetic shape is:

```nix
sys.services.grafana = {
  domain = "metrics.example.test";
  oidc = {
    enable = false;
    rootUrl = "https://metrics.example.test/";
    authUrl = "https://id.example.test/authorize";
    tokenUrl = "https://id.example.test/api/oidc/token";
    apiUrl = "https://id.example.test/api/oidc/userinfo";
    clientId = "replace-with-this-instance-public-id";
    clientSecretFile = "/run/secrets/grafana-blizzard/oidc_client_secret";
    allowedGroups = [ "oidc-grafana-blizzard" ];
  };
};
```

The module never reads the secret during evaluation. On activation, systemd
loads it as `oidc-client-secret`; Grafana's file provider reads only
`/run/credentials/grafana.service/oidc-client-secret`. The path must be absolute
and outside `/nix/store`. Both SOPS activation modes are supported: with
`sops.useSystemdActivation = false`, the activation script installs the secret
before services start and Grafana does not require a nonexistent producer unit.
With `sops.useSystemdActivation = true`, Grafana requires and starts after the
declared `sops-install-secrets.service`; an absent producer fails evaluation.
In either mode, its SOPS declaration must include
`restartUnits = [ "grafana.service" ]` so rotation reloads the credential.
Create that host-specific declaration only when the instance is approved for
activation. Never reuse Blizzard's client, secret, callback or admission group
for Snowfall, and never put a secret value in `extraSettings`.

The coexistence configuration requests `openid email profile groups`, explicit
group admission and PKCE with TLS verification. Grafana requires the `groups`
scope because pinned Pocket ID emits its admission claim only when that scope
is requested. This is the documented Grafana-specific exception to the
migration plan's default `openid email profile` policy. Roles stay local,
email-based insecure lookup and provider administrator assignment stay off.
Automatic login stays off, and form/Basic authentication remain available. These
settings are applied after `extraSettings` to preserve this phase's recovery
and role contract. A later password-removal change needs its own acceptance
and review; this interface intentionally has no such switch.

The [upstream Generic OAuth reference](https://grafana.com/docs/grafana/latest/setup-grafana/configure-access/configure-authentication/generic-oauth/)
documents group filtering, PKCE and manual role synchronization. Group claims
must actually be emitted for the configured client; missing/nonmatching groups
must deny access in the real relying-party test. The
[authentication reference](https://grafana.com/docs/grafana/latest/setup-grafana/configure-access/configure-authentication/)
describes insecure email lookup. These references guide configuration, not
runtime validation of this installation.

## Public checks and remaining acceptance

`checks.x86_64-linux.grafana-oidc` evaluates the real Grafana, Traefik and pinned
SOPS modules using public inputs and synthetic instance settings. It checks the
disabled default/service, independent clients/roots, valid subpaths, explicit
admission and its required scope, local role policy, recovery coexistence,
runtime credential reference, both SOPS producer modes, endpoint transport,
and rejection of missing systemd producers, insecure URLs, store secrets, empty
groups and mismatched callbacks. SOPS tooling is substituted and encrypted-file
validation is disabled; the real activation defaults and
producer-declaration conditions are retained. The runtime secret files do not
exist in the fixture: successful evaluation demonstrates that it does not
read them.
These checks validate configuration, not a provider login or application
identity-linking behavior.

Before Blizzard's cutover, settle R-05, revalidate Immich, inventory Grafana
users/organizations/roles/dashboards/alerts and service-account automation,
register only Blizzard's exact client/callback/group and preserve the local
administrator. Create a new Pocket-backed Grafana identity; do not adopt an
existing account by matching email. Test denied admission and conflicting
identity claims, local recovery, datasource/alert continuity, machine tokens,
session revocation, restart and rollback. Complete seven consecutive clean
days for Blizzard before Snowfall. Keep both password-hardening decisions
separate. Avalanche remains configuration-only until a stable browser URL is
chosen. No runtime identity or recovery gate is closed by the source tests.

See [Gitea and MAS configuration preparation](identity-oidc-preparation.md) for
the independent source interfaces and their remaining credential/account gates.

## Remaining R-06 service work

| Service | Source boundary and next acceptance |
| --- | --- |
| Immich | Existing native OAuth wiring and runtime secret remain unchanged; revalidate admission, browser/mobile callbacks, disabled-password recovery and rollback first |
| Grafana Blizzard, then Snowfall | Interface and public contracts prepared; independent runtime clients and serial acceptance pending |
| Gitea | Prepared opt-in coexistence through the existing settings interface; the pinned CLI has no protected secret handoff, so the `PocketID` source remains a protected manual admin operation. Require authenticated account linking and prove repository/admin/PAT/Git-over-HTTP continuity |
| MAS last | Prepared opt-in stable provider/callback and separate native runtime credential with `on_conflict=fail`, explicit email-trust acknowledgement and producer ordering; runtime linking, rotation and Matrix clients/device/session recovery remain |
| Actual, disabled | Current guest uses `microvmServices.actual` and native `services.actual.settings`; extending only the old wrapper would miss it. Verify the locked runtime-credential interface before claiming configuration-ready |
| Paperless/Mealie, disabled | Keep configuration-only; mail/environment delivery and safe stable-subject linking still need focused preparation and version verification |

Public primary-package identities were refreshed without evaluating private
inputs. They are not deployed versions or a renewed compatibility verdict:

| Package | Primary pin version |
| --- | --- |
| Pocket ID | 2.19.3 |
| Grafana | 13.3.2 |
| Gitea | 28.4.0 |
| MAS | 1.30.0 |
| Immich | 3.4.2 |
| Actual | 26.11.0 |
| Paperless | 3.5.1 |
| Mealie | 3.31.0 |

The public nixpkgs revision is `dd3cfcafd3168dacca0c76edcb40f60247041ade`.
Host/guest overlays can select different packages. Refresh each exact evaluated
consumer and its identity semantics before runtime changes; retain the older
support report as dated research rather than silently treating it as current.
