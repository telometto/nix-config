# Glance on Blizzard

Blizzard serves Glance at `https://dashboard.<public-domain>` through Cloudflare
Tunnel and Traefik. The new dashboard requires an `admin` login even on
networks that bypass Cloudflare Access.
Keep the external Access policy in place.

Local processes can connect directly to the loopback listener and supply
their own `X-Forwarded-For` header. Both modes set `server.proxied = false`.
Glance logs the [TCP peer address](https://github.com/glanceapp/glance/blob/v0.8.8/internal/glance/glance.go#L369-L382),
so its logs cannot distinguish individual clients behind Traefik.

The [dashboard package](../hosts/blizzard/services/glance.nix) patches
[Glance's login limiter](https://github.com/glanceapp/glance/blob/v0.8.8/internal/glance/auth.go#L132-L175)
to share one counter across Traefik and all direct connections, regardless
of the local source address. Five failed attempts within a five-minute window
can block even a correct login for everyone with HTTP 429. Wait for the
interval in the `Retry-After` header before trying again. A successful login
resets the counter.

The pinned private input controls the rollout. **Without the
`secrets.glanceFile` export, the existing calendar remains in place.** With
that export, the [host module](../hosts/blizzard/services/glance.nix) enables
all six pages together with authentication. Missing required keys then prevent
successful provisioning. An enabled integration also requires its key.

Glance and Traefik use `127.0.0.1:604` for both the calendar and the
dashboard. Browsers can still send session cookies and submit an open login
form to the same hostname after a rollback. Keep the host's
[`net.ipv4.ip_unprivileged_port_start`](https://docs.kernel.org/networking/ip-sysctl.html#ip-variables)
above 604 so an unprivileged process cannot claim the port during a restart.
Glance keeps its dynamic user. Its systemd unit disables `PrivateUsers` to
use `CAP_NET_BIND_SERVICE` in the host namespace and restricts binds to
IPv4 TCP port 604. The host's privileged processes remain trusted.

The authenticated dashboard queries Prometheus even when no optional
integrations are enabled. Set `sys.services.prometheus.listenAddress` to
an IPv4 loopback address (`127.0.0.0/8`) or `[::1]`. Keep the brackets for IPv6
because the Prometheus listener, Grafana datasource and Glance queries all
append a port to this address. Glance sends no credentials with its five
queries and trusts the process listening on loopback port 11009. While
Prometheus is down, another local process could bind that port and supply
false readings.

## Provision the private input

Stage the encrypted file and export on a separate private branch until you
are ready for rollout. Once the export reaches the branch tracked by
`nix-secrets`, the [lock updater](../.github/workflows/update-nix-lock.yml)
can pick it up every three hours and enable auto-merge if its checks and
review conditions pass. Blizzard's monthly `nixos-rebuild boot` upgrade can
then prepare the dashboard for the next boot. That same upgrade can reboot
Blizzard unattended if the kernel, kernel modules or initrd differ from the
running system and the reboot check runs after 00:00 and before 02:30 local
time. A Glance change alone does not trigger a reboot.

1. In the private `nix-secrets` checkout, include Blizzard's age recipient
   in the creation rule for `secrets/glance.yaml`. Use SOPS to create the
   encrypted file. Under a top-level `glance` mapping, supply three string keys.

   - `secret_key` holds the output of `glance secret:make`. Keep it stable
     across rebuilds. Rotating it signs everyone out.
   - `password_hash` holds a bcrypt hash for the `admin` account. Use a
     local tool that prompts for the password, such as `htpasswd -nBC 12 admin`,
     and keep only the hash after the colon. Store no plaintext password.
   - `weather_location` holds the city and country accepted by
     [Glance weather](https://github.com/glanceapp/glance/blob/v0.8.8/docs/configuration.md#weather).
     The widget hides the label. Glance sends the location to Open-Meteo for
     geocoding and forecasting. Failed lookups can show the location in an
     error on the authenticated page. Check screenshots before sharing them.

1. Add these outputs to the private flake alongside its other exports.
   If it defines a SOPS routing module, keep the `glance/` keys assigned
   to this file.

   ```nix
   secrets.glanceFile = ./secrets/glance.yaml;
   glanceIntegrations = [ ];
   ```

1. When ready, publish the encrypted file and private flake changes together. In this
   repository, update only that input with `nix flake update nix-secrets`.
   Review the lockfile change and run the checks below before rollout.

SOPS installs root-readable files under `/run/secrets/glance/`. The NixOS
Glance module replaces `_secret` references at startup in
`/run/glance/glance.yaml`. Keep that rendered file private. Never copy it
into a diagnostic report. Each configured key requests a restart of
`glance.service` on rotation. The authenticated service waits for
`sops-install-secrets.service` to finish before reading the new files.

## Optional integrations

Add names to the private flake's `glanceIntegrations` list and the corresponding
keys under `glance` in the encrypted file in the same revision. Use dedicated
read-only credentials where supported. Enter raw values without an authorization
scheme. Omit a name when the available credential would grant too much access.

| Name | Key | Data |
| --- | --- | --- |
| `github` | `github_token` | Notifications, failed nix-config workflows, repository activity and releases |
| `gitea` | `gitea_token` | Unread notifications |
| `jellyfin` | `jellyfin_api_key` | Playing titles and new arrivals |
| `seerr` | `seerr_api_key` | Pending count and recent requests |
| `immich` | `immich_api_key` | Server photo and video totals |
| `sonarr` | `sonarr_api_key` | Up to eight episodes from today through the next six days in UTC |
| `radarr` | `radarr_api_key` | Cinema, digital and physical releases in the next week |
| `sabnzbd` | `sabnzbd_api_key` | Queue, speed and progress |
| `qbittorrent` | `qbittorrent_api_key` | Download progress and speeds via the [5.2+ Web API](https://github.com/qbittorrent/qBittorrent/wiki/API-Key-Authentication-%28%E2%89%A5v5.2.0%29) |

For example, `glanceIntegrations = [ "immich" "jellyfin" ];` requires only
`immich_api_key` and `jellyfin_api_key` in addition to the three required keys.

Glance links to Grafana dashboards and **Alert rules** when Grafana is enabled
and Traefik publishes its route. The bookmark opens the full list of rules.
Removing the route or disabling Grafana hides the bookmarks and card links.
Local Prometheus readings remain available.

Do not provision a Grafana token. Glance ignores a stale `grafana` selection
and does not request `grafana_token` from SOPS. Blizzard's loopback HTTP
listener cannot authenticate Grafana to Glance if another process takes the
port during downtime. Fleet CPU and active alerts are available through
Grafana itself.

For Immich, create a dedicated API key owned by an administrator and grant
only `server.statistics`. The [server statistics endpoint](https://github.com/immich-app/immich/blob/v3.4.3/server/src/controllers/server.controller.ts#L118-L126)
requires both admin ownership and that permission. If you cannot issue
such a key, omit `immich` from `glanceIntegrations`.

For the GitHub inbox, use a classic personal access token with the
[`notifications` scope](https://docs.github.com/en/apps/oauth-apps/building-oauth-apps/scopes-for-oauth-apps).
GitHub's [`GET /notifications` endpoint](https://docs.github.com/en/rest/activity/notifications#list-notifications-for-the-authenticated-user)
rejects fine-grained personal access tokens and GitHub App tokens, so the inbox
can show “Activity unavailable” even when repository widgets work. If a classic
token or its permissions are unacceptable, omit `github` from `glanceIntegrations`.
Do not grant `repo` just for notifications.

qBittorrent supports one API key, so check existing consumers before rotating
it. Glance queries the guest directly for download progress. Blizzard forwards
the Web UI port on `enp8s0` only, so Glance omits the qBittorrent bookmark,
monitor entry and widget title link.

Without optional keys the dashboard still includes the six pages, weather,
service checks, local Prometheus data, public GitHub widgets, feeds and
markets. Home includes a SearXNG bookmark in Favourites only when the VM and
its publication are enabled. Enter queries on SearXNG itself so Glance never
puts search terms in a URL. The server defaults to POST. Some Android browsers
and saved SearXNG preferences can select GET, which exposes terms in the URL.

Selected integrations can query enabled VMs locally even without
publication. Their widgets omit the title link unless a browser route exists.
Disabling a VM removes its API widgets. Jellyfin also requires
[`vmServiceReady`](../vms/jellyfin-settings.nix) for guest requests. Setting
`vpsIPv4` to null hides Jellyfin browser links and monitor entries in Glance.
The [LAN forward](jellyfin-vps.md#direct-home-lan-access) is independent.
Keep both `lanIPv4Subnet` and `vpsIPv4` null to complete the administrator
wizard privately.

Guest API requests use plain HTTP. When a dashboard widget connects directly
to a [registered guest IP](../vms/vm-registry.nix), Glance binds the socket
to the guest's `hostBridge` or the [shared bridge](../vms/microvm-network-defaults.nix).
Linux [`SO_BINDTODEVICE`](https://man7.org/linux/man-pages/man7/socket.7.html)
keeps these connections on the selected interface even if the default route
points elsewhere. A missing bridge fails the connection. Loopback metrics
and public feeds keep their normal routes.

The bridge and guest still need to be trusted. Binding the socket does not
encrypt HTTP or authenticate the listener. Before provisioning keys, verify
the guest address and service. If a widget fails after network maintenance,
check `ip link show <bridge>` and `ip route get <guest-ip> oif <bridge>`.
Restore connectivity and refresh after the widget cache expires.

Blizzard patches Glance for the authenticated dashboard so custom API
widgets stop at the first redirect. This keeps API keys and the SABnzbd
form on the configured endpoint. If a service moves, update the widget to
use its final URL. RSS feeds still follow redirects. When a widget expects
JSON, a blank or malformed response triggers the widget’s unavailable
message even on HTTP 200. Glance logs a generic error and omits the response
body.

The [page files](../lib/glance/) control the content. Icons and
Gruvbox CSS are served locally. Service monitors check VM HTTP endpoints from
Blizzard. They do not test public DNS, Cloudflare Access or the user's login.
If a local Prometheus query fails, the card replaces its previous readings
with “Metrics unavailable” on the next refresh after the one-minute cache
expires. A dash means the query succeeded but the sample is missing or `NaN`.
Exportarr omits empty queues, so Media shows `0` for a missing TV or film
queue only when Prometheus successfully scraped the corresponding Sonarr or
Radarr exporter. A failed or absent scrape leaves a dash. A successful
scrape alone cannot confirm that the upstream API is healthy.

## Verify and maintain

```sh
nix build --no-link .#checks.x86_64-linux.glance
nix build --no-link .#nixosConfigurations.blizzard.config.system.build.toplevel
```

The Glance check validates the base, full and prefixed configurations with
synthetic secrets. It renders the full layout with News renamed to Daily News
and the prefixed layout with the original title. Both must serve the expected
title at `/news` with the same script policy. Local HTTP fixtures exercise
login and custom widgets. A blank or truncated notification response must
show “Activity unavailable” without logging the private title. A valid empty
array must show “No unread notifications”. The fixtures reject
unexpected credential headers, including any on SABnzbd requests, which carry
the API key in the form body. A second HTTP server verifies that guest API
redirects stop and a redirected RSS feed still loads. For both the calendar
and dashboard, the check verifies the Traefik backend, Glance listener and
systemd bind restrictions. The host assertion rejects an unprivileged port
threshold of 604 and accepts 605. The check validates the five local PromQL
expressions with `promtool`.
It checks the Grafana card and bookmark links against the dashboard UIDs
provisioned on Blizzard. It tests VAT-inclusive electricity readings with
negative prices and a second price area.
It evaluates the Media query against synthetic Exportarr samples and checks
all ten rows, including how empty queues differ from unavailable targets.
It checks that the Media page shows a real zero as `0`, missing and `NaN`
readings as dashes, and SABnzbd speeds in KiB/s, including rates below 1 KiB/s.
It checks the calendar, login and six dashboard page scripts against the
Traefik policy, both with and without an old `theme=default-light` cookie.
Keep the theme picker disabled in both modes. The dashboard uses explicit
page slugs for routes and script hashes so changing a display name leaves
both intact. Recheck the scripts after changing slugs or upgrading Glance. On
upgrades, review the login, HTTP transport and custom API patches in the
[host module](../hosts/blizzard/services/glance.nix). The build checks the
shared login limit, reset and expiry with synthetic peers. It also checks
the dialer's bridge map against the complete VM registry. With the guest
bridge absent, both widget clients and custom API requests with either
`allow-insecure` setting must return `ENODEV` without sending a request to
the loopback test server.

After a separately authorized deployment, check that
`sysctl -n net.ipv4.ip_unprivileged_port_start` reports a value above 604
and that `sudo ss -ltnp 'sport = :604'` shows Glance on IPv4 loopback.
Open `https://dashboard.<public-domain>` through Traefik in a private browser
window and verify Cloudflare Access where applicable. Before provisioning,
confirm the calendar shows the current month and dates. A successful HTTP
response alone can still leave the page blank if the browser blocks the script.

After provisioning, confirm the Glance sign-in screen appears before any
dashboard content. Check all six pages, the hidden location label and links.
Compare live metrics with Grafana. Three panels in the [Arr services
dashboard](../dashboards/shared/arr-services.json) still use older metric
names. Until those panels are updated, select Prometheus in Grafana Explore
and run these [Glance queries](../lib/glance/monitoring.nix) as instant
queries for the Media page.

| Library & queues row | PromQL |
| --- | --- |
| Enabled indexers | `sum(prowlarr_indexer_enabled_total{job="arr-exporter"})` |
| TV missing subs | `sum(bazarr_episode_subtitles_missing_total{job="arr-exporter"})` |
| Films missing subs | `sum(bazarr_movie_subtitles_missing_total{job="arr-exporter"})` |

To remove an optional integration, remove its name and key together and
update the pin.

## Roll back to the calendar

Keep the protected listener in this revision. Remove the `secrets.glanceFile`
export from the tracked private branch, update the pin and check pending lock
updates. Reverting only the pin lets the next automated update bring the
export back. After rollback, repeat the port checks and reload the same
proxied URL. Confirm the month and dates appear without a Glance login.
The calendar needs no Glance credentials or SOPS startup dependency.

Before restoring an older generation that routes to port `11064` or lacks
the listener guard, withdraw the dashboard route from both Cloudflare Tunnel
and Traefik. Verify that neither tunnel nor direct requests reach the backend.
Keep the route withdrawn across the rollback, including any reboot, until
you have verified the protected listener and Traefik target again. If the
older generation would republish the route, rebuild it with the route
disabled before deploying it.

If requests may have reached an untrusted listener, rotate `secret_key`
before re-enabling login. Also replace the admin password and its
`password_hash` if a login form could have been submitted. Rotating the key
invalidates existing sessions but cannot protect a later form submission.
