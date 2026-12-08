# Browser authentication gateway design (R-11)

Design prepared 2026-12-05; pending operator review. This is a separate work
package from native OIDC (R-06). It creates no provider client, middleware,
listener, firewall exception, session store or enabled service.

## Scope and proposed first pilot

Protect one interactive browser surface with OAuth2 Proxy and Traefik
ForwardAuth while retaining its existing network boundary and backend
authentication. The proposed first candidate is Blizzard's Tailnet Traefik
dashboard. Its current router matches a Tailnet hostname and `/api` or
`/dashboard`, with security headers; the hostname alone does not restrict
sources. Inventory real dashboard API consumers and prove the allowed-source
boundary before selecting it. This candidate is an inference from the small
source surface, not an approved pilot or evidence of current exposure.

Exclude native OIDC services, Plex/native media clients, SSH/PAM/VPN, federation,
webhooks and machine APIs from a blanket browser gate. SearXNG has JSON output,
so it is not presumed browser-only. Firefox is last because its alternate
paths expose a remotely controlled browser. R-06 need not finish before this
design; R-05 provider recovery must pass before a real pilot.

```mermaid
flowchart LR
  B[Allowed browser] --> T[Traefik: source check and sanitized headers]
  T --> A[ForwardAuth: local OAuth2 Proxy]
  A --> P[Pocket ID: exact client and admission group]
  T --> U[One protected backend]
  B --> C[Same-origin callback route]
  C --> A
  O[Independent operator SSH and console] --> R[Declarative recovery]
```

## Threat model

| Threat | Required control and negative proof |
| --- | --- |
| A client spoofs identity or forwarded headers | Sanitize at the trusted ingress and before the auth hop; forged identity, host and scheme never grant access |
| A valid provider account lacks service admission | Require an explicit group allowlist and stable issuer/subject binding; unrelated users are denied |
| A direct port or alternate route skips the gate | Inventory host forwards, IPv4/IPv6, LAN, Tailnet, VM and peer paths; close or independently authenticate each path |
| A stolen/stale session outlives removal | Bound lifetime, documented invalidation and measured revocation delay; test removal against an already-open session |
| Login redirects leak codes or allow external destinations | Exact HTTPS callback, same-origin return URLs, state/nonce and PKCE verification; reject forged/encoded external destinations |
| Provider or gateway outage becomes a bypass | Deny protected requests on timeout/error; independent operator recovery never opens public access |
| An app receives provider tokens or unintended roles | No provider token forwarding; keep backend credentials and role authority separate |
| An innocent API/health client receives a login page | Declare browser and machine routes separately; preserve protocol errors and existing credential checks |

Trusted components are the host, ingress, gateway, selected provider and its
administrators. Host-root compromise and a compromised provider are outside
the gateway's ability to repair. CrowdSec and compatibility/security headers
remain separate controls; neither establishes user admission.

## Implementation contract

The future module must be opt-in and fail evaluation when a requested gate
has no configured provider, group, credential files, cookie key or middleware.
Authentication intent must be a separate publication property from CSP
compatibility policy. Existing publication stays unchanged until a route is
explicitly selected. A protected route cannot silently become ungated when
the gateway is disabled or unhealthy.

Start with one host-local loopback gateway per pilot origin, an unprivileged
service user, runtime `LoadCredential`/equivalent files, a private runtime
directory and a service-specific session key. No plaintext credential enters
the store, command line or public evidence. Harden filesystem, capabilities,
namespaces and address families with a disposable service test. Add local
liveness and a separate synthetic authenticated/denied probe. Alerts must
distinguish provider discovery, callback and session-store failures.

Use one manually reviewed Pocket ID client, exact issuer and HTTPS callback,
minimal scopes and a dedicated admission group. Bind users by issuer and
subject; email changes must not relink identities or grant backend admin.
An unverified email must not become an identity/admission shortcut. Keep
administrator passkeys and operator-assisted recovery independent of this
gateway. Provider settings and any `email_verified` exception need review
against the pinned versions before implementation.

Keep callback/start/logout routes on the same pilot origin, with explicit
priority ahead of the protected catch-all and the same source boundary.
Only those gateway endpoints bypass their own ForwardAuth check. Use a
documented unauthenticated browser response; do not turn application 403s
into login loops. Machine requests receive their intended 401/403 response,
without interactive redirects. Do not send request bodies to the auth hop.

Middleware order is source restriction, removal of untrusted identity and
forwarding headers, existing request security controls, ForwardAuth, then
the backend. Review the pinned Traefik version's forwarded-header semantics:
the generic module's trusted private/Tailnet ranges are not a valid inherited
trust decision. Blizzard currently trusts ingress forwarding only from
loopback. Configure exact trusted ingress addresses at the entrypoint before
enabling forwarding trust on the auth middleware. The auth service trusts
only Traefik; its listener must not be directly reachable by clients.

Strip caller-supplied identity headers and use an explicit, minimal response
header allowlist. Default to no identity header injection where the backend
does not consume it. Never forward ID/access/refresh tokens or elevate
backend roles from headers. On protected browser routes, preserve the
backend's own authentication cookies and application Authorization credentials
when that backend requires them; remove the gateway session/CSRF cookies
before the backend hop. The auth hop must receive only its own session and
required request metadata, not backend credentials. Prove this selective
filtering with the pinned stack before admitting a pilot: stripping every
cookie would break backend authentication, and the design does not assume
Traefik's static header middleware can parse cookies. If no supported filter
exists, revise the integration before activation. For a later machine route, preserve application
Authorization/API credentials only after its route/source contract is
reviewed; a path exclusion is not authentication.

## Session and recovery contract

Use a host-only cookie, a unique name/key per origin, Secure, HttpOnly and
reviewed SameSite behavior. Do not set a shared parent-domain cookie. Test
callback CSRF/state/nonce, cookie refresh, WebSockets and logout against the
locked package. Return URLs must stay on the exact protected origin.

Proposed pilot bounds are a 15-minute maximum session lifetime and a measured
revocation bound no longer than that lifetime. These are proposed acceptance
limits, not a claim that group removal instantly revokes existing sessions.
Choose cookie-only versus server-side session storage only after testing
individual revocation and logout. If individual revocation is unavailable,
document the bounded lifetime and key-rotation/global-logout procedure; do
not claim immediate revocation. Rotation must invalidate old sessions without
requiring deletion of the provider database or backend state.

Recovery requires tested provider recovery, separate operator SSH/console,
restorable runtime secrets/session keys and a known-good configuration.
On gateway outage, protected routes stay denied. Roll back the selected route
and module declaratively through the controlled R-12 path; preserve the
existing Tailnet/source boundary and backend authentication. Do not publish
an emergency anonymous route. A configuration rollback does not restore or
downgrade application databases.

## Ordered delivery and acceptance

1. Review this design and choose the pilot, allowed sources and actual API
   consumers. Refresh the exact locked OAuth2 Proxy/Traefik/provider versions.
1. Add an opt-in module and explicit route authentication intent. Test rendered
   disabled, enabled, missing-provider and unavailable-gateway configurations.
1. Use a disposable identity provider and synthetic users to test allowed and
   denied admission, spoofed headers, redirects, callback CSRF, stale sessions,
   group removal, cookie/key rotation, provider/gateway outage and recovery.
1. Prove no bypass through direct forwards, LAN/Tailnet/VM peers, IPv6,
   alternate hostnames or unprotected API/WebSocket routes. Preserve native
   clients and source-restricted machine credentials for later services.
1. Only after separate activation approval, record an R-09/R-12 receipt,
   measured health and rollback evidence for one pilot. Expansion requires a
   fresh service inventory; it is not a global middleware switch.

## Decisions awaiting the operator

| Decision | Proposed default | Effect while unanswered |
| --- | --- | --- |
| Select Blizzard's Tailnet dashboard as first pilot? | Consider it only after confirming API consumers and allowed sources | No client or service is created; other roadmap work can continue |
| Approve the 15-minute session/revocation bound and admission group? | Separate service group, host-only sessions | Remains a design proposal; no provider/session policy changes |
| Is an independent gateway repository wanted? | Keep this design as a separate work package until implementation ownership is chosen | No external repository is created |

## Source and upstream evidence

Source inspected: [Blizzard ingress and dashboard](../hosts/blizzard/security/traefik.nix),
[publication adapter](../modules/virtualisation/microvm-base.nix),
[Traefik helpers](../lib/traefik.nix) and
[native OIDC exclusions](pocket-id-migration-plan.md#exclusions).

The upstream [OAuth2 Proxy Traefik integration](https://oauth2-proxy.github.io/oauth2-proxy/next/configuration/integrations/traefik/)
describes the authentication endpoint and redirect alternatives. The
[Traefik 3.6 ForwardAuth reference](https://doc.traefik.io/traefik/v3.6/reference/routing-configuration/http/middlewares/forwardauth/)
documents forwarding trust and response-header controls. Reviewed 2026-12-05;
these references are design inputs, not proof for the repository's pinned
versions. Do not copy examples until their options and failure behavior are
verified in the disposable check.
