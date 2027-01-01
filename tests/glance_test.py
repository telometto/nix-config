"""Render the custom widgets against local fixtures, with no live API calls."""

import base64
import hashlib
import http.client
import json
import os
import queue
import re
import secrets
import socket
import subprocess
import sys
import tempfile
import threading
import time
from contextlib import closing
from datetime import UTC, date, datetime, timedelta
from html.parser import HTMLParser
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit


VM_HOSTS = json.loads(os.environ["VM_HOSTS"])
PROMETHEUS_URL = os.environ["PROMETHEUS_URL"]
PROMETHEUS_PATH = urlsplit(PROMETHEUS_URL).path
COMMON_HEADERS = {"host", "user-agent", "accept-encoding", "accept", "connection"}
PRIVATE_TITLE = b"synthetic-private-notification"


def check_promql(filename, query, cases, *, eval_time="0m"):
    tests = [
        {
            "interval": "1m",
            "input_series": inputs,
            "promql_expr_test": [
                {"expr": query, "eval_time": eval_time, "exp_samples": samples}
            ],
        }
        for inputs, samples in cases
    ]
    Path(filename).write_text(json.dumps({"tests": tests}))
    subprocess.run(["promtool", "test", "rules", filename], check=True)


def check_github_requests(pages):
    # Check the original destinations before switching to the HTTP fixture.
    requests = [
        (url.scheme, url.path)
        for page in pages
        for column in page["columns"]
        for widget in column["widgets"]
        for target in re.findall(r'newRequest "([^"]+)"', widget.get("template", ""))
        if (url := urlsplit(target)).netloc == "api.github.com"
    ]
    assert sorted(requests) == [
        ("https", "/notifications"),
        ("https", "/repos/telometto/nix-config/actions/runs"),
    ], requests


def check_media_metrics(pages):
    (query,) = [
        widget["options"]["query"]
        for page in pages
        if page["name"] == "Media"
        for column in page["columns"]
        for widget in column["widgets"]
        if widget.get("options", {}).get("url") == PROMETHEUS_URL
    ]
    # Distinct samples catch both missing series and swapped row labels.
    metrics = {
        "tv": "sonarr_queue_total",
        "episodes": "sonarr_episode_missing_total",
        "movies": "radarr_queue_total",
        "missing": "radarr_movie_missing_total",
        "books": "readarr_book_total",
        "wanted": "readarr_book_missing_total",
        "subs": "bazarr_episode_subtitles_missing_total",
        "filmsubs": "bazarr_movie_subtitles_missing_total",
        "indexers": "prowlarr_indexer_enabled_total",
        "latency": "prowlarr_indexer_average_response_time_ms",
    }
    series = []
    expected = []
    for value, (row, metric) in enumerate(metrics.items(), 1):
        series.append(
            {"series": f'{metric}{{job="arr-exporter"}}', "values": str(value)}
        )
        expected.append({"labels": f'{{row="{row}"}}', "value": value})

    def scrape(service, up):
        return {
            "series": f'up{{job="arr-exporter",arr_service="{service}"}}',
            "values": str(up),
        }

    sonarr = scrape("sonarr", 1)
    radarr = scrape("radarr", 1)
    cases = [
        ([*series, sonarr, radarr], expected),
        # An empty queue has no series. Only its own successful scrape implies zero.
        ([sonarr, scrape("radarr", 0)], [{"labels": '{row="tv"}', "value": 0}]),
        ([scrape("sonarr", 0), radarr], [{"labels": '{row="movies"}', "value": 0}]),
        ([], []),
    ]
    check_promql("media.yml", query, cases)
    return query, {row: str(value) for value, row in enumerate(metrics, 1)}


def check_homelab_metrics(pages):
    queries = {
        widget["title"]: widget["options"]["query"]
        for page in pages
        if page["name"] == "Homelab"
        for column in page["columns"]
        for widget in column["widgets"]
        if widget.get("options", {}).get("url") == PROMETHEUS_URL
    }
    samples = {}

    def card(title, inputs, readings):
        query = queries[title]
        series = [
            {
                "series": name,
                "values": f"{value}+0x5" if isinstance(value, int) else value,
            }
            for name, value in inputs.items()
        ]
        expected = [
            {"labels": f'{{row="{row}"}}', "value": value}
            for row, value in readings.items()
        ]
        check_promql(f"{title}.yml", query, [(series, expected)], eval_time="5m")
        # Serve the same values that promtool verified, as Prometheus strings.
        samples[query] = {row: str(value) for row, value in readings.items()}

    card(
        "Blizzard",
        {
            'node_cpu_seconds_total{job="node",mode="idle",cpu="0"}': "0+24x5",
            'node_cpu_seconds_total{job="node",mode="idle",cpu="1"}': "0+48x5",
            "node_memory_MemAvailable_bytes": 2 * 1024**3,
            "node_memory_MemTotal_bytes": 8 * 1024**3,
            'node_hwmon_temp_celsius{sensor="a"}': 38,
            'node_hwmon_temp_celsius{sensor="b"}': 54,
            # At t=300 seconds the host has been up for 1.5 days.
            "node_boot_time_seconds": -129300,
            "node_rapl_package_joules_total": "0+1500x5",
            'node_systemd_unit_state{name="microvm@a.service",state="active"}': 1,
            'node_systemd_unit_state{name="other.service",state="active"}': 1,
        },
        {"cpu": 40, "ram": 75, "temperature": 54, "uptime": 1.5, "power": 25, "vms": 1},
    )
    card(
        "ZFS",
        {
            'zfs_pool_health{pool="a"}': 0,
            'zfs_pool_health{pool="b"}': 1,
            'zfs_pool_allocated_bytes{pool="a"}': 1024**4,
            'zfs_pool_allocated_bytes{pool="b"}': 2560 * 1024**3,
            'zfs_pool_free_bytes{pool="a"}': 2 * 1024**4,
            'zfs_pool_free_bytes{pool="b"}': 3 * 1024**4,
        },
        {"pools": 2, "issues": 1, "used": 3.5, "free": 5},
    )
    card(
        "Eaton UPS",
        {
            "network_ups_tools_battery_charge": 95,
            "network_ups_tools_battery_runtime": 600,
            "network_ups_tools_ups_load": 32,
            "network_ups_tools_ups_realpower": 240,
        },
        {"battery": 95, "runtime": 10, "load": 32, "watts": 240},
    )
    return samples


def check_electricity(pages):
    selected = os.environ["PRICE_AREA"]
    other = {"NO1": "NO2", "NO2": "NO1"}[selected]
    cards = {
        page["name"]: widget["options"]["query"]
        for page in pages
        for column in page["columns"]
        for widget in column["widgets"]
        if widget.get("title") == f"{selected} · NOK/kWh"
    }
    assert cards.keys() == {"Home", "Homelab", "Finance"}, cards.keys()
    (query,) = set(cards.values())

    def sample(metric, area, tax, value):
        return {
            "series": f'electricity_{metric}_nok_per_kwh{{area="{area}",tax="{tax}"}}',
            "values": str(value),
        }

    # A higher price elsewhere must not win either max aggregation.
    series = [
        sample(metric, area, "incl_mva", value)
        for metric, price in [("spot_price", 1), ("total_cost", 2)]
        for area, value in [(selected, price), (other, 9)]
    ]
    expected = [
        {"labels": '{row="spot"}', "value": 1},
        {"labels": '{row="total"}', "value": 2},
    ]
    # With negative prices, max would pick the pre-tax value without a VAT filter.
    negative = [
        sample("spot_price", selected, "excl_mva", -1),
        sample("spot_price", selected, "incl_mva", -1.25),
        sample("total_cost", selected, "excl_mva", -0.8),
        sample("total_cost", selected, "incl_mva", -1),
    ]
    expected_negative = [
        {"labels": '{row="spot"}', "value": -1.25},
        {"labels": '{row="total"}', "value": -1},
    ]
    check_promql(
        "electricity.yml", query, [(series, expected), (negative, expected_negative)]
    )
    return query


class InlineScripts(HTMLParser):
    def __init__(self):
        super().__init__()
        self.scripts = []
        self.current = None

    def handle_starttag(self, tag, attrs):
        if tag != "script":
            return
        attrs = dict(attrs)
        if "src" in attrs:
            return
        # Include classic JavaScript MIME types and modules, ignoring data blocks.
        kind = (attrs.get("type") or "").strip().lower()
        if kind in ("", "module") or re.fullmatch(
            r"(?:application|text)/(?:x-)?(?:java|ecma)script"
            r"|text/(?:javascript1\.[0-5]|jscript|livescript)",
            kind,
        ):
            self.current = []

    def handle_data(self, data):
        if self.current is not None:
            self.current.append(data)

    def handle_endtag(self, tag):
        if tag == "script" and self.current is not None:
            self.scripts.append("".join(self.current))
            self.current = None


class UnexpectedAPIHeaders(AssertionError):
    """Keep expected and received credentials out of test failures."""


class FixtureServer(ThreadingHTTPServer):
    # Wait for request handlers in server_close before checking their errors.
    daemon_threads = False
    redirect_status = None

    def __init__(self, *args, **kwargs):
        self.errors = queue.SimpleQueue()
        super().__init__(*args, **kwargs)

    def handle_error(self, request, client_address):
        error = sys.exception()
        if isinstance(error, UnexpectedAPIHeaders):
            error = error.with_traceback(None)
        self.errors.put(error)

    def server_close(self):
        super().server_close()
        if not self.errors.empty():
            raise self.errors.get_nowait()


class RedirectTarget(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        self.send_error(400)
        raise AssertionError("Glance followed a custom API redirect")

    def do_GET(self):
        if self.path != "/feed.xml":
            self.send_error(400)
            raise AssertionError("Glance followed a custom API redirect")
        self.send_response(200)
        self.send_header("Content-Type", "application/rss+xml")
        self.end_headers()
        self.wfile.write(
            b'<rss version="2.0"><channel><title>Fixture</title>'
            b"<item><title>Redirected article</title><link>https://example.invalid/</link>"
            b"</item></channel></rss>"
        )


class Fixtures(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def parse_request(self):
        if not super().parse_request():
            return False
        # The default 501 for CONNECT and other methods bypasses handle_error.
        if self.command not in ("GET", "POST"):
            self.send_error(405)
            raise AssertionError("Unexpected HTTP method in Glance fixture")
        return True

    def expect(self, host, header, value):
        assert urlsplit(self.path).netloc == host
        # Each API gets one application header. For SABnzbd it is the form
        # content type only, since the credential belongs in the body.
        allowed = COMMON_HEADERS | {header.lower()}
        if self.command == "POST":
            allowed.add("content-length")
        if (
            self.headers.get_all("Host") != [host]
            or self.headers.get_all(header) != [value]
            or any(name.lower() not in allowed for name in self.headers)
        ):
            self.send_error(400)
            raise UnexpectedAPIHeaders("Unexpected Glance API headers")

    @staticmethod
    def promql(params):
        (query,) = params["query"]
        assert query.strip()
        return query

    def do_POST(self):
        self.expect(
            VM_HOSTS["sabnzbd"], "Content-Type", "application/x-www-form-urlencoded"
        )
        url = urlsplit(self.path)
        assert url.path == "/api" and not url.query
        body = self.rfile.read(int(self.headers["Content-Length"]))
        assert parse_qs(body, keep_blank_values=True) == {
            b"mode": [b"queue"],
            b"output": [b"json"],
            b"limit": [b"5"],
            b"apikey": [b"synthetic-sabnzbd_api_key"],
        }
        self.reply(
            {
                "queue": {
                    "noofslots": 7,
                    "speed": "512" if self.server.slow_sabnzbd else "123 K",
                    "kbpersec": "0.50" if self.server.slow_sabnzbd else "123.00",
                    "slots": [{"percentage": "37", "filename": "Demo.nzb"}],
                }
            }
        )

    def do_GET(self):
        url = urlsplit(self.path)
        path = url.path
        query = parse_qs(url.query, keep_blank_values=True)
        assert "synthetic" not in self.path
        if self.path == "/feed":
            assert self.headers["Host"] == f"127.0.0.1:{self.server.server_port}"
            assert all(name.lower() in COMMON_HEADERS for name in self.headers)
            self.redirect(302, "/feed.xml")
        elif path == PROMETHEUS_PATH:
            # Only direct, unauthenticated requests belong to local Prometheus.
            host = f"127.0.0.1:{self.server.server_port}"
            if (
                self.path.partition("?")[0] != path
                or self.headers.get_all("Host") != [host]
                or any(name.lower() not in COMMON_HEADERS for name in self.headers)
                or query.keys() != {"query"}
                or len(query["query"]) != 1
            ):
                self.send_error(400)
                raise AssertionError("Unexpected local Prometheus request")
            expression = self.promql(query)
            self.server.local_queries.add(expression)
            if self.server.local_failure == "plain":
                self.send_response(503)
                self.send_header("Content-Type", "text/plain")
                self.end_headers()
                self.wfile.write(b"Service unavailable")
                return
            if self.server.local_failure == "json":
                self.reply({"status": "error", "error": "bad query"})
                return
            samples = self.server.local_samples.get(expression, {})
            rows = [
                {"metric": {"row": row}, "value": [1, value]}
                for row, value in samples.items()
            ]
            self.reply(
                {"status": "success", "data": {"result": rows}},
                503 if self.server.local_failure == "http" else 200,
            )
        elif path == "/notifications":
            self.expect(
                "api.github.com", "Authorization", "Bearer synthetic-github_token"
            )
            assert query == {"per_page": ["6"]}
            if self.server.notification_body is not None:
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.end_headers()
                self.wfile.write(self.server.notification_body)
                return
            self.reply([{"subject": {"title": "GitHub notification"}}])
        elif path == "/api/v1/notifications":
            self.expect(
                VM_HOSTS["gitea"], "Authorization", "token synthetic-gitea_token"
            )
            self.server.gitea_query = query
            notifications = []
            # Gitea includes pinned items by default, even when already read.
            if "status-types" not in query:
                notifications.append(
                    {
                        "pinned": True,
                        "unread": False,
                        "subject": {"title": "Pinned item"},
                    }
                )
            if not self.server.pinned_only:
                notifications.append(
                    {"unread": True, "subject": {"title": "Gitea notification"}}
                )
            self.reply(notifications)
        elif path == "/repos/telometto/nix-config/actions/runs":
            self.expect(
                "api.github.com", "Authorization", "Bearer synthetic-github_token"
            )
            assert query == {
                "status": ["failure"],
                "per_page": ["5"],
            }
            self.reply({"workflow_runs": [{"name": "Test workflow"}]})
        elif path == "/api/v3/calendar":
            start = date.fromisoformat(query["start"][0][:10])
            end = start + timedelta(days=7)
            if self.headers["Host"] == VM_HOSTS["sonarr"]:
                received_on = datetime.now(UTC).date()
                assert self.server.media_requested_utc <= start <= received_on
                self.expect(VM_HOSTS["sonarr"], "X-Api-Key", "synthetic-sonarr_api_key")
                assert query["includeSeries"] == ["true"]
                assert query["start"] == [f"{start}T00:00:00Z"]
                assert query["end"] == [f"{end}T00:00:00Z"]
                self.server.episode_dates = [
                    start + timedelta(days=min(i, 6)) for i in range(9)
                ]

                def episode(title, day):
                    return {
                        "series": {"title": title},
                        "airDate": str(day - timedelta(days=1)),
                        "airDateUtc": f"{day}T00:00:00Z",
                    }

                episodes = [episode("End boundary", end)]
                if not self.server.empty_week:
                    episodes += [
                        episode(f"Series {i}", day)
                        for i, day in enumerate(self.server.episode_dates, 1)
                    ]
                self.reply(episodes)
            else:
                received_on = date.today()
                assert self.server.media_requested_local <= start <= received_on
                self.expect(VM_HOSTS["radarr"], "X-Api-Key", "synthetic-radarr_api_key")
                assert query["start"] == [str(start)]
                assert query["end"] == [str(end)]
                self.server.film_start = start
                films = [{"title": "Film boundary", "physicalRelease": str(end)}]
                if not self.server.empty_week:
                    # Radarr can return older cinema dates before today's opening.
                    films += [
                        {
                            "title": f"Online film {i}",
                            "inCinemas": f"{start - timedelta(days=60)}T00:00:00Z",
                            "digitalRelease": str(end - timedelta(days=1)),
                        }
                        for i in range(1, 9)
                    ]
                    films.append(
                        {
                            "title": "Cinema film",
                            "inCinemas": f"{start}T00:00:00Z",
                            "physicalRelease": str(start + timedelta(days=1)),
                        }
                    )
                self.reply(films)
        elif path in ("/Sessions", "/Items"):
            self.expect(
                VM_HOSTS["jellyfin"],
                "Authorization",
                'MediaBrowser Token="synthetic-jellyfin_api_key"',
            )
            if path == "/Sessions":
                assert not url.query
                self.reply([{"NowPlayingItem": {"Name": "Test stream"}}])
            else:
                assert query == {
                    "Recursive": ["true"],
                    "IncludeItemTypes": ["Movie,Episode"],
                    "SortBy": ["DateCreated"],
                    "SortOrder": ["Descending"],
                    "Limit": ["6"],
                }
                self.reply({"Items": [{"Name": "Test addition"}]})
        elif path == "/api/v2/torrents/info":
            self.expect(
                VM_HOSTS["qbittorrent"],
                "Authorization",
                "Bearer synthetic-qbittorrent_api_key",
            )
            assert query == {
                "filter": ["downloading"],
                "sort": ["dlspeed"],
                "reverse": ["true"],
                "limit": ["5"],
            }
            downloads = [{"name": "Idle torrent", "progress": 0.1, "dlspeed": 0}] * 5
            if not self.server.idle_downloads:
                downloads[0] = {
                    "name": "Test download",
                    "progress": 0.58,
                    "dlspeed": 2048,
                }
                downloads[1] = {
                    "name": "Slow download",
                    "progress": 0.999,
                    "dlspeed": 512,
                }
                downloads[2] = {"name": "Complete", "progress": 1, "dlspeed": 1024}
                downloads[3] = {
                    "name": "Below 58%",
                    "progress": 0.57999,
                    "dlspeed": 4096,
                }
            self.reply(downloads)
        elif path == "/api/server/statistics":
            self.expect(VM_HOSTS["immich"], "X-Api-Key", "synthetic-immich_api_key")
            self.reply({"photos": 123, "videos": 2})
        elif path in ("/api/v1/request/count", "/api/v1/request"):
            self.expect(VM_HOSTS["overseerr"], "X-Api-Key", "synthetic-seerr_api_key")
            if path.endswith("/count"):
                self.reply({"pending": 1, "total": 17})
            else:
                assert query == {"take": ["5"], "sort": ["added"]}
                self.reply({"results": [{"id": 34, "type": "movie"}]})
        else:
            # Send a status so Glance doesn't log the request URL on a connection error.
            self.send_error(404)
            raise AssertionError("Unexpected GET in Glance fixture")

    def redirect(self, status, path):
        self.send_response(status)
        self.send_header("Location", self.server.target + path)
        self.end_headers()

    def reply(self, data, status=200):
        # Redirect only after checking the original destination and credentials.
        if self.server.redirect_status and self.headers["Host"] in VM_HOSTS.values():
            self.redirect(self.server.redirect_status, "/unexpected-api")
            return
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(json.dumps(data).encode())


def readings_from(html):
    return dict(re.findall(r"<dt>([^<]+)</dt>\s*<dd>\s*([^<]+?)\s*</dd>", html))


def check_shells(request, paths, session=None):
    csp = os.environ["GLANCE_CSP"]
    policy = csp.split("script-src ")[1].split(";")[0]
    sources = set(policy.split())
    expected_sources = {"'self'"}

    def scripts_at(path, cookie):
        headers = {"Cookie": cookie} if cookie else {}
        response, shell = request(path, headers=headers)
        assert response.status == 200, path
        if path == "/news":
            title = os.environ["NEWS_TITLE"]
            assert f"<title>{title}</title>" in shell, "Unexpected title at /news"
        parser = InlineScripts()
        parser.feed(shell)
        parser.close()
        assert parser.scripts, path
        return parser.scripts

    for path in paths:
        # Old theme selections must leave each inline script unchanged.
        cookie = session if path != "/login" else None
        scripts = scripts_at(path, cookie)
        themed = "; ".join(filter(None, [cookie, "theme=default-light"]))
        assert scripts_at(path, themed) == scripts, path
        for script in scripts:
            digest = base64.b64encode(hashlib.sha256(script.encode()).digest()).decode()
            expected_sources.add(f"'sha256-{digest}'")
    assert sources == expected_sources, {
        "missing": expected_sources - sources,
        "unexpected": sources - expected_sources,
    }
    assert "'unsafe-inline'" in csp.split("style-src ")[1].split(";")[0].split()


def check(port, marker, server):
    client = http.client.HTTPConnection("127.0.0.1", port, timeout=10)

    def request(path, body=None, headers=None):
        client.request("GET" if body is None else "POST", path, body, headers or {})
        response = client.getresponse()
        return response, response.read().decode()

    for _ in range(100):
        try:
            response, _ = request("/")
            break
        except ConnectionRefusedError:
            client.close()
            time.sleep(0.05)
    else:
        raise RuntimeError("Glance did not start")
    if server is None:
        check_shells(request, ["/"])
        response, html = request("/api/pages/calendar/content/")
        assert response.status == 200 and "widget-type-calendar" in html
        return

    assert response.status == 303 and response.getheader("Location") == "/login"
    assert request("/api/pages/home/content/")[0].status == 401
    # A different listener could have acquired the port before Glance bound it.
    # Authenticate only over the connection that served this render's login page.
    response, login = request("/login")
    if response.status != 200 or marker not in login or client.sock is None:
        raise RuntimeError("Could not verify the Glance fixture before login")
    response, _ = request(
        "/api/authenticate",
        json.dumps({"username": "admin", "password": "synthetic"}),
        {"Content-Type": "application/json"},
    )
    assert response.status == 200
    headers = {"Cookie": response.getheader("Set-Cookie").split(";")[0]}

    if server.notification_body is not None:
        response, html = request("/api/pages/development/content/", headers=headers)
        empty_inbox = server.notification_body == b"[]"
        assert response.status == 200
        assert html.count("Activity unavailable") == int(not empty_inbox)
        assert html.count("No unread notifications") == int(empty_inbox)
        assert PRIVATE_TITLE.decode() not in html
        return

    if server.redirect_status:
        server.media_requested_utc = datetime.now(UTC).date()
        server.media_requested_local = date.today()
        for page, message, count in [
            ("media", "Service unavailable", 9),
            ("development", "Activity unavailable", 1),
            ("news", "Redirected article", 1),
        ]:
            response, html = request(f"/api/pages/{page}/content/", headers=headers)
            assert response.status == 200
            assert html.count(message) == count, (page, server.redirect_status)
        return

    def homelab():
        response, html = request("/api/pages/homelab/content/", headers=headers)
        assert response.status == 200
        return html

    if server.local_failure == "plain":
        # Let the one-second test cache expire without restarting Glance.
        server.local_failure = None
        healthy = homelab()
        assert "40%" in healthy
        server.local_failure = "plain"
        time.sleep(1.1)
        failed = homelab()
        assert "40%" not in failed, "Stale CPU reading after plain-text 503"
        assert failed.count("Metrics unavailable") == 4
        server.local_failure = None
        time.sleep(1.1)
        recovered = homelab()
        assert "Metrics unavailable" not in recovered
        assert readings_from(recovered) == readings_from(healthy)
        return

    if server.local_failure:
        assert homelab().count("Metrics unavailable") == 4, server.local_failure
        return

    check_shells(
        request,
        ["/login", "/", "/homelab", "/media", "/development", "/news", "/finance"],
        headers["Cookie"],
    )

    for asset in ["icons.svg", "gruvbox.css"]:
        assert request(f"/assets/{asset}", headers=headers)[0].status == 200
    for name, expected in {
        "home": [],
        "homelab": [],
        "media": [
            "Test stream",
            "Test addition",
            "7 jobs · 0.50 KiB/s" if server.slow_sabnzbd else "7 jobs · 123.00 KiB/s",
            "37% · Demo.nzb",
            "123 photos",
            "17 total",
            "Request #34",
        ],
        "development": ["GitHub notification", "Test workflow"],
        "news": ["Norway"],
        "finance": [],
    }.items():
        if name == "media":
            # Allow midnight during the request in each calendar's time zone.
            server.media_requested_utc = datetime.now(UTC).date()
            server.media_requested_local = date.today()
        response, html = request(f"/api/pages/{name}/content/", headers=headers)
        assert response.status == 200
        assert "synthetic" not in html
        if name == "development":
            assert "Pinned item" not in html
            assert ("No unread notifications" in html) == server.pinned_only
            assert ("Gitea notification" in html) != server.pinned_only
            assert server.gitea_query == {"limit": ["6"], "status-types": ["unread"]}
        readings = readings_from(html)
        if name in ("home", "homelab", "finance"):
            assert readings["Spot incl. VAT"] == "0.732"
            assert readings["Total"] == "1.123"
        if name == "homelab":
            assert readings["CPU"] == "40%"
            assert readings["Memory"] == "75%"
            assert readings["Hottest sensor"] == "54 °C"
            assert readings["Uptime"] == "1.5 d"
            assert readings["CPU package"] == "25 W"
            assert readings["Active VMs"] == "1"
            assert readings["Pools"] == "2"
            assert readings["Non-online"] == "1"
            assert readings["Allocated"] == "3.5 TiB"
            assert readings["Free"] == "5 TiB"
            assert readings["Battery"] == "95%"
            assert readings["Runtime"] == "10 min"
            assert readings["Load"] == "32%"
            assert readings["Draw"] == "240 W"
        if name == "media":
            if server.sparse_media:
                assert readings["TV queue"] == "0"
                assert readings["Film queue"] == "—"
                assert readings["Missing episodes"] == "7"
                assert readings["Missing books"] == "—"
                assert readings["Indexer latency"] == "42 ms"
            else:
                assert readings == {
                    "TV queue": "1",
                    "Missing episodes": "2",
                    "Film queue": "3",
                    "Missing films": "4",
                    "Books": "5",
                    "Missing books": "6",
                    "TV missing subs": "7",
                    "Films missing subs": "8",
                    "Enabled indexers": "9",
                    "Indexer latency": "10 ms",
                }, readings
            assert "Idle torrent" not in html
            assert ("No active downloads" in html) == server.idle_downloads
            if not server.idle_downloads:
                assert "Test download" in html and "58% · 2 KiB/s" in html
                assert "Slow download" in html and "99% · 512 B/s" in html
                assert "100% · 1 KiB/s" in html
                assert "57% · 4 KiB/s" in html
            assert "End boundary" not in html
            assert "Film boundary" not in html
            assert html.count("Nothing scheduled this week") == (
                2 if server.empty_week else 0
            )
            if not server.empty_week:
                for i, day in enumerate(server.episode_dates[:8], 1):
                    assert (
                        f'Series {i} <span class="color-primary">{day}</span>' in html
                    )
                assert "Series 9" not in html
                start = server.film_start
                releases = re.findall(
                    r'<li>([^<]+) <span class="color-primary">(Cinema|Digital|Physical) · ([^<]+)</span></li>',
                    html,
                )
                assert releases == [
                    ("Cinema film", "Cinema", str(start)),
                    ("Cinema film", "Physical", str(start + timedelta(days=1))),
                    *[
                        (f"Online film {i}", "Digital", str(start + timedelta(days=6)))
                        for i in range(1, 7)
                    ],
                ], releases
        for text in expected:
            assert text in html, (name, text, html[:1000])


def check_rejected_methods():
    # Glance can ignore a failed request, so the proxy must fail the render.
    for method, target in [
        ("CONNECT", "unrelated.invalid:443"),
        ("DELETE", "http://unrelated.invalid/"),
    ]:
        try:
            with FixtureServer(("127.0.0.1", 0), Fixtures) as server:
                with closing(
                    http.client.HTTPConnection(*server.server_address, timeout=5)
                ) as client:
                    client.request(method, target)
                    server.handle_request()
                    with client.getresponse() as response:
                        response.read()
        except AssertionError as error:
            assert str(error) == "Unexpected HTTP method in Glance fixture"
        else:
            raise AssertionError("Fixture ignored an unexpected HTTP method")


def check_rejected_api_headers():
    # Keep each request otherwise valid so only the extra header causes rejection.
    immich = f"http://{VM_HOSTS['immich']}/api/server/statistics"
    key = {"X-Api-Key": "synthetic-immich_api_key"}
    github = "http://api.github.com/notifications?per_page=6"
    auth = {"Authorization": "Bearer synthetic-github_token"}
    sabnzbd = f"http://{VM_HOSTS['sabnzbd']}/api"
    form = {"Content-Type": "application/x-www-form-urlencoded"}
    body = "mode=queue&output=json&limit=5&apikey=synthetic-sabnzbd_api_key"
    with FixtureServer(("127.0.0.1", 0), Fixtures) as server:
        server.slow_sabnzbd = False
        for target, headers, data in [
            (immich, key | auth, None),
            (github, auth | key, None),
            (immich, key | {"Cookie": "synthetic"}, None),
            (immich, key | {"x-api-key": "synthetic"}, None),
            (sabnzbd, form | auth, body),
            (sabnzbd, form | key, body),
            (sabnzbd, form | {"Cookie": "synthetic"}, body),
        ]:
            with closing(
                http.client.HTTPConnection(*server.server_address, timeout=5)
            ) as client:
                client.request("POST" if data else "GET", target, data, headers)
                server.handle_request()
                with client.getresponse() as response:
                    response.read()
                    assert response.status == 400, "Fixture accepted extra API headers"
            error = server.errors.get(timeout=5)
            assert isinstance(error, UnexpectedAPIHeaders)
            assert str(error) == "Unexpected Glance API headers"
            # Traceback source lines can include the expected header value.
            assert error.__traceback__ is None


def check_rejected_prometheus_requests():
    # A proxy request can reuse a known query without changing the query set.
    target = f"{PROMETHEUS_PATH}?query=up"
    with FixtureServer(("127.0.0.1", 0), Fixtures) as server:
        server.local_queries = {"up"}
        server.local_samples = {}
        host = f"127.0.0.1:{server.server_port}"
        for path, headers in [
            (f"http://unrelated.invalid{target}", {"Authorization": "synthetic"}),
            (f"http://{host}{target}", {}),
            (target, {"Host": "127.0.0.1"}),
            (target, {"Authorization": "synthetic"}),
            (target, {"Cookie": "synthetic"}),
            (target, {"X-Api-Key": "synthetic"}),
            (target + "&extra=", {}),
            (target + "&query=up", {}),
        ]:
            with closing(
                http.client.HTTPConnection(*server.server_address, timeout=5)
            ) as client:
                client.request("GET", path, headers=headers)
                server.handle_request()
                with client.getresponse() as response:
                    response.read()
                    assert response.status == 400
            assert isinstance(server.errors.get(timeout=5), AssertionError)


def run_glance(config, server=None, env=None):
    marker = secrets.token_hex(16)
    config.setdefault("branding", {})["app-name"] = marker
    with socket.socket() as listener:
        listener.bind(("127.0.0.1", 0))
        port = listener.getsockname()[1]
        config["server"]["port"] = port
        Path("offline.json").write_text(json.dumps(config))
    # Inspect both streams after shutdown without printing request URLs on failure.
    with tempfile.TemporaryFile() as output:
        with subprocess.Popen(
            ["glance", "--config", "offline.json"],
            env=env,
            stdout=output,
            stderr=subprocess.STDOUT,
        ) as process:
            try:
                check(port, marker, server)
            finally:
                process.terminate()
        if server and server.notification_body not in (None, b"[]"):
            output.seek(0)
            logs = output.read()
            assert b"invalid response JSON" in logs
            assert PRIVATE_TITLE not in logs, "Glance logged a private response body"


config = json.loads(Path(sys.argv[1]).read_text())
if "auth" not in config:
    assert [
        widget["type"]
        for page in config["pages"]
        for column in page["columns"]
        for widget in column["widgets"]
    ] == ["calendar"]
    run_glance(config)
    sys.exit(0)

check_rejected_methods()
check_rejected_api_headers()
check_rejected_prometheus_requests()
with (
    FixtureServer(("127.0.0.1", 0), Fixtures) as server,
    FixtureServer(("127.0.0.1", 0), RedirectTarget) as target,
):
    threading.Thread(target=server.serve_forever, daemon=True).start()
    threading.Thread(target=target.serve_forever, daemon=True).start()
    server.target = f"http://127.0.0.1:{target.server_port}"
    proxy = f"http://127.0.0.1:{server.server_port}"
    env = dict(os.environ, HTTP_PROXY=proxy, HTTPS_PROXY=proxy, NO_PROXY="")
    check_github_requests(config["pages"])
    media_query, media_samples = check_media_metrics(config["pages"])
    server.local_samples = {
        **check_homelab_metrics(config["pages"]),
        check_electricity(config["pages"]): {"spot": "0.732", "total": "1.123"},
    }
    configured_queries = set()
    # Keep the actual page layout. Replace widgets that contact third parties.
    for page in config["pages"]:
        for column in page["columns"]:
            for i, widget in enumerate(column["widgets"]):
                if widget["type"] == "custom-api":
                    # Go bypasses proxies on loopback. Redirect local Prometheus
                    # directly and preserve the Host of all other destinations.
                    assert "url" not in widget, widget["title"]
                    options = widget.get("options", {})
                    if "query" in options:
                        assert options["url"] == PROMETHEUS_URL, widget["title"]
                        query = options["query"]
                        assert query.strip(), widget["title"]
                        configured_queries.add(query)
                        options["url"] = proxy + PROMETHEUS_PATH
                        widget["cache"] = "1s"
                    widget["template"] = widget["template"].replace(
                        "https://api.github.com/", "http://api.github.com/"
                    )
                elif widget["type"] == "rss" and widget["title"] == "Norway":
                    widget["feeds"] = [{"url": proxy + "/feed"}]
                else:
                    column["widgets"][i] = {
                        "type": "html",
                        "source": widget.get("title", "fixture"),
                    }

    def render(
        *,
        empty_week=False,
        idle_downloads=False,
        pinned_only=False,
        slow_sabnzbd=False,
        sparse_media=False,
        local_failure=None,
        notification_body=None,
        redirect_status=None,
    ):
        # Each render gets a fresh widget cache.
        server.empty_week = empty_week
        server.idle_downloads = idle_downloads
        server.pinned_only = pinned_only
        server.slow_sabnzbd = slow_sabnzbd
        server.sparse_media = sparse_media
        # The sparse case omits the film queue and returns rows out of display order.
        server.local_samples[media_query] = (
            {"latency": "42", "wanted": "NaN", "tv": "0", "episodes": "7"}
            if sparse_media
            else media_samples
        )
        server.local_failure = local_failure
        server.notification_body = notification_body
        server.redirect_status = redirect_status
        run_glance(config, server, env)

    try:
        server.local_queries = set()
        render()
        assert len(configured_queries) == 5
        assert server.local_queries == configured_queries
        Path("queries.json").write_text(json.dumps(sorted(server.local_queries)))
        render(
            empty_week=True,
            idle_downloads=True,
            pinned_only=True,
            slow_sabnzbd=True,
            sparse_media=True,
        )
        # A success-shaped body must not mask a local Prometheus HTTP error.
        render(local_failure="http")
        render(local_failure="json")
        render(local_failure="plain")
        render(notification_body=b'[{"subject":{"title":"' + PRIVATE_TITLE + b'"')
        render(notification_body=b"[]")
        render(notification_body=b"")
        render(notification_body=b"  \t\n")
        for status in (302, 307, 308):
            render(redirect_status=status)
    finally:
        server.shutdown()
        target.shutdown()
