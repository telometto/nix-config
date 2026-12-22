"""Steam launch wrapper and socket-activated nftables helper for NixOS."""

from dataclasses import dataclass
import errno
from http.client import HTTPException
import ipaddress
import json
import os
from pathlib import Path
import re
import secrets
import socket
import struct
import subprocess
import sys
import time
import urllib.request

SOCKET = "/run/steam-sdr.sock"
CGROUP = Path("/sys/fs/cgroup")
MAX_MESSAGE = 256 * 1024
MAX_FEED = 4 * 1024 * 1024
MAX_TABLES = 4
MAX_ADDRESSES = 4096
LIMIT_ERROR = f"limit of {MAX_TABLES} filtered games reached, unblock one first"
CLEANUP_INTERVAL = 2
UPDATE_TTL = 30
ERRORS = (ValueError, OSError, RuntimeError, subprocess.SubprocessError, HTTPException)
USAGE = """steam-sdr run COMMAND [ARGS...]   launch a filtered game in its own scope
steam-sdr ips                     print the current blocklist (no privileges)
steam-sdr block | refresh         update a live game's rules
steam-sdr unblock                 remove the rules without stopping the game
steam-sdr status                  inspect the scope and drop counters
APPID defaults to 730. SDR_URL accepts HTTPS or a trusted local file:// fixture.
"""


def app_id(value):
    if not isinstance(value, str) or not re.fullmatch(r"[1-9][0-9]{0,9}", value):
        raise ValueError("invalid APPID")
    if int(value) > 4294967295:
        raise ValueError("APPID out of range")
    return value


def address(raw, family=None):
    if not isinstance(raw, str) or "%" in raw:
        raise ValueError("expected an unscoped IP literal")
    ip = ipaddress.ip_address(raw)
    if family is not None and ip.version != family:
        raise ValueError(f"invalid ipv{family} address")
    # A mapped literal belongs in an IPv6 feed field but targets IPv4.
    if ip.version == 6 and ip.ipv4_mapped is not None:
        return ip.ipv4_mapped
    return ip


def parse_feed(data):
    doc = json.loads(data)
    if not isinstance(doc, dict) or doc.get("success", True) is not True:
        raise ValueError("Valve returned an unsuccessful response")
    pops = doc.get("pops")
    if not isinstance(pops, dict):
        raise ValueError("missing POP map")
    allowed = set(os.environ.get("STEAM_SDR_ALLOWED_POPS", "lhr mad").split())
    keep, block = set(), set()
    for pop, entry in pops.items():
        if not isinstance(entry, dict) or not isinstance(entry.get("relays", []), list):
            raise ValueError(f"invalid POP {pop!r}")
        for relay in entry.get("relays", []):
            if not isinstance(relay, dict) or all(
                relay.get(key) is None for key in ("ipv4", "ipv6")
            ):
                raise ValueError("missing relay address")
            for family in (4, 6):
                key = f"ipv{family}"
                if relay.get(key) is not None:
                    ip = address(relay[key], family)
                    (keep if pop in allowed else block).add(ip)
    if not keep or not (block - keep):
        raise ValueError("no allowed relays or empty blocklist, refusing update")
    return [str(ip) for ip in sorted(block - keep, key=lambda a: (a.version, int(a)))]


class HTTPSRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        if not newurl.startswith("https://"):
            raise ValueError("insecure redirect")
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def download(app):
    url = os.environ.get("SDR_URL") or (
        f"https://api.steampowered.com/ISteamApps/GetSDRConfig/v1/?appid={app}"
    )
    if not url.startswith(("https://", "file:///")):
        raise ValueError("SDR_URL must use HTTPS or file:///")
    with urllib.request.build_opener(HTTPSRedirect).open(url, timeout=12) as response:
        data = response.read(MAX_FEED + 1)
    if len(data) > MAX_FEED:
        raise ValueError("oversized SDR response")
    return parse_feed(data)


def fetch(app, deadline):
    # Bound DNS, redirects and trickling reads together. A socket timeout only
    # limits individual reads. subprocess.run kills and reaps a stalled worker.
    remaining = deadline - time.monotonic()
    if remaining <= 0:
        raise TimeoutError("SDR download deadline expired")
    try:
        result = subprocess.run(
            [sys.executable, "-I", __file__, "_fetch", app],
            capture_output=True,
            timeout=remaining,
        )
    except subprocess.TimeoutExpired as exc:
        raise TimeoutError("SDR download deadline expired") from exc
    if result.returncode:
        message = (
            result.stderr.decode(errors="replace").strip().removeprefix("steam-sdr: ")
        )
        raise RuntimeError(message or "SDR download failed")
    return json.loads(result.stdout)


def scope_name(app):
    return f"steam-sdr-{app}.scope"


def scope(uid, app):
    return (
        CGROUP
        / "user.slice"
        / f"user-{uid}.slice"
        / f"user@{uid}.service"
        / "app.slice"
        / scope_name(app)
    )


def active_id(path):
    try:
        inode = path.stat().st_ino
        if (
            "populated 1" in (path / "cgroup.events").read_text().splitlines()
            and path.stat().st_ino == inode
        ):
            return inode
    except OSError as exc:
        # An open cgroup.events can return ENODEV when the scope disappears.
        if exc.errno not in (errno.ENOENT, errno.ENODEV):
            raise
    return None


def has_launcher(path, pid):
    try:
        with (path / "cgroup.procs").open() as processes:
            return any(line.strip() == str(pid) for line in processes)
    except FileNotFoundError:
        return False


def rules(table, path, inode, uid, ips, generation):
    # The broker re-parses every address. Never pass client-provided nft text.
    if not isinstance(ips, list) or not 1 <= len(ips) <= MAX_ADDRESSES:
        raise ValueError("invalid address count")
    groups = {4: set(), 6: set()}
    for raw in ips:
        ip = address(raw)
        groups[ip.version].add(str(ip))
    relative = path.relative_to(CGROUP)
    match = f'meta skuid {uid} socket cgroupv2 level {len(relative.parts)} "{relative}"'
    lines = [
        f"create table inet {table} {{",
        f' comment "steam-sdr:{inode}:{generation}";',
    ]
    drops = []
    for version, proto in ((4, "ip"), (6, "ip6")):
        if groups[version]:
            items = ", ".join(sorted(groups[version]))
            lines += [
                f" set v{version} {{ type ipv{version}_addr; elements = {{ {items} }}; }}"
            ]
            drops += [f"  {match} {proto} daddr @v{version} counter drop"]
    lines += [
        " chain output {",
        "  type filter hook output priority -5; policy accept;",
        *drops,
        " }",
        "}",
    ]
    return "\n".join(lines) + "\n"


def nft(binary, script, *options):
    result = subprocess.run(
        [binary, *options, "-f", "-"],
        input=script,
        text=True,
        capture_output=True,
        timeout=10,
    )
    if result.returncode:
        raise RuntimeError(result.stderr.strip()[:1200] or "nft failed")
    return result.stdout


@dataclass(frozen=True)
class Binding:
    path: Path
    inode: int
    handle: int
    generation: str | None

    def destroy(self):
        return f"destroy table inet handle {self.handle}\n"


@dataclass(frozen=True)
class Update:
    pid: int
    op: str
    inode: int
    token: str
    expires: float


class Broker:
    """Serialize nft changes, but let clients download outside the helper."""

    def __init__(self, binary, uid):
        self.binary = binary
        self.uid = uid
        self.pending = {}
        self.unverified = None
        self.next_scan = time.monotonic() + CLEANUP_INTERVAL
        self.scan()

    def scan(self):
        # Recover the original binding, even if the same scope name was reused.
        listing = json.loads(nft(self.binary, "list tables inet\n", "-j"))
        live = {}
        unmarked = set()
        prefix = f"steam_sdr_{self.uid}_"
        for item in listing["nftables"]:
            table = item.get("table", {})
            name = table.get("name", "")
            if not name.startswith(prefix) or table.get("family") != "inet":
                continue
            try:
                app = app_id(name.removeprefix(prefix))
            except ValueError:
                continue
            # Legacy inode-only markers still count towards the limit and cleanup.
            marker = re.fullmatch(
                r"steam-sdr:([0-9]+)(?::([0-9a-f]{16}))?", table.get("comment", "")
            )
            if marker:
                live[name] = Binding(
                    scope(self.uid, app),
                    int(marker[1]),
                    int(table["handle"]),
                    marker[2],
                )
            else:
                unmarked.add(name)
        self.live, self.unmarked = live, unmarked

    def idle(self):
        if self.pending or self.unverified or self.live:
            return False
        # A reload can restore a table after an earlier empty listing.
        self.scan()
        return not self.live

    def cleanup(self):
        # A reload can restore a missing table while other games keep us busy.
        # A failed transaction readback (live is None) needs an immediate scan.
        now = time.monotonic()
        if self.unverified or self.live is None or now >= self.next_scan:
            self.scan()
            self.next_scan = now + CLEANUP_INTERVAL
        if self.unverified:
            self.reconcile_install()
        for name, update in list(self.pending.items()):
            if update.expires <= now:
                del self.pending[name]
        self.prune_stale()

    def reconcile_install(self):
        # A restore can fill the last slot between the count and the create.
        # Keep the attempt until both readback and any rollback have succeeded.
        table, expected = self.unverified
        if len(self.live) > MAX_TABLES:
            self.prune_stale(exclude=table)
        rolled_back = len(self.live) > MAX_TABLES and self.remove(
            table, expected=expected, over_limit_only=True
        )
        self.unverified = None
        return rolled_back

    def prune_stale(self, *, exclude=None):
        for name, binding in list(self.live.items()):
            if name != exclude and active_id(binding.path) != binding.inode:
                self.remove(name, stale_only=True)

    def remove(self, table, *, expected=None, stale_only=False, over_limit_only=False):
        # A firewall reload may restore the marker under a new handle.
        self.scan()
        # Decide capacity from the same listing that supplies the rollback handle.
        if over_limit_only and len(self.live) <= MAX_TABLES:
            return False
        for _ in range(2):
            binding = self.live.get(table)
            if not binding:
                return False
            if expected and (binding.inode, binding.generation) != expected:
                return False
            if stale_only and active_id(binding.path) == binding.inode:
                return False
            self.apply(binding.destroy())
            replacement = self.live.get(table)
            if not replacement:
                return True
            if not stale_only or replacement == binding:
                raise RuntimeError("table removal could not be verified")
            # Retry a replacement once using the readback. If reloads persist,
            # leave it tracked for the next cleanup instead of restarting.
        return False

    def apply(self, script):
        self.live = None
        try:
            nft(self.binary, script)
        finally:
            # Even a timed-out nft process may have committed its transaction.
            self.scan()

    def process(self, peer, request):
        pid, uid, _ = peer
        if uid != self.uid:
            raise ValueError("unexpected peer user")
        if not isinstance(request, dict):
            raise ValueError("invalid request")
        app = app_id(request.get("app"))
        op = request.get("op")
        table = f"steam_sdr_{uid}_{app}"
        path = scope(uid, app)
        if op == "unblock":
            self.pending.pop(table, None)
            self.remove(table)
            if table in self.unmarked:
                raise RuntimeError(
                    f"unmarked table {table} left in place, filtering unknown"
                )
            return f"{table} removed or already absent"
        inode = active_id(path)
        if op == "status":
            self.scan()
            if active_id(path) != inode:
                return f"{path.name} changed, filtering unknown"
            if table in self.unmarked:
                state = "active" if inode else "inactive"
                return f"{path.name} {state}, unmarked table {table}, filtering unknown"
            if not inode:
                return f"{path.name} inactive"
            binding = self.live.get(table)
            if binding is None:
                return f"{path.name} active, filtering off"
            if binding.inode != inode:
                # A restore can bind the old rules to the new scope by path.
                return f"{path.name} active, stale marker on {table}, filtering unknown"

            def still_current():
                # A reload can remove or reassign the name used by list chain.
                self.scan()
                return self.live.get(table) == binding and active_id(path) == inode

            try:
                counters = nft(self.binary, f"list chain inet {table} output\n")
            except ERRORS:
                if still_current():
                    raise
            else:
                if still_current():
                    return counters.strip()
            return f"{path.name} or table {table} changed, filtering unknown"
        if op not in ("start", "block", "refresh"):
            raise ValueError("invalid operation")
        if not inode:
            raise ValueError("no active game scope, launch with steam-sdr run first")
        if op == "start" and not has_launcher(path, pid):
            raise ValueError("launcher is outside the expected scope")

        # A later update or unblock supersedes any download already in flight.
        if request.get("prepare") is True:
            token = secrets.token_hex(16)
            self.pending[table] = Update(
                pid, op, inode, token, time.monotonic() + UPDATE_TTL
            )
            return token
        update = self.pending.get(table)
        if (
            not update
            or update.expires <= time.monotonic()
            or (update.pid, update.op, update.inode, update.token)
            != (pid, op, inode, request.get("token"))
        ):
            raise ValueError("update expired, superseded or scope changed")
        del self.pending[table]
        ips = request.get("ips")
        # A reload can restore the previous rules for the very same scope.
        generation = secrets.token_hex(8)
        script = rules(table, path, inode, uid, ips, generation)
        # Count restored tables and replace only the current marked handle.
        self.scan()
        current = self.live.get(table)
        if len(self.live) >= MAX_TABLES and (not current or current.inode != inode):
            # A restored table for a previous launch of this app is stale too.
            self.prune_stale()
            current = self.live.get(table)
        new_game = not current or current.inode != inode
        if new_game and len(self.live) >= MAX_TABLES:
            raise ValueError(LIMIT_ERROR)
        if current:
            # A reload can take this game's slot. Require the counted handle
            # to exist or abort the entire batch, including the create.
            script = f"delete table inet handle {current.handle}\n" + script
        # Replace both families in one netlink transaction. Re-check the scope
        # because nft resolves its path independently during that transaction.
        expected = (inode, generation)
        if new_game:
            # The broker runs cleanup before accepting the next request, even
            # when a timeout or failed readback interrupts this installation.
            self.unverified = (table, expected)
        self.apply(script)
        if new_game and (self.reconcile_install() or len(self.live) > MAX_TABLES):
            raise ValueError(LIMIT_ERROR)
        installed = self.live.get(table)
        if not installed or (installed.inode, installed.generation) != expected:
            raise RuntimeError("installed rules could not be verified")
        if active_id(path) != inode or (op == "start" and not has_launcher(path, pid)):
            self.remove(table, expected=expected)
            raise ValueError("game scope changed during update")
        return f"{table}: {len(ips)} addresses, scope {path.name}"


def receive(stream):
    # A socket timeout alone resets on each read, blocking the cleanup loop
    # indefinitely if a client sends a partial message a few bytes at a time.
    deadline = time.monotonic() + stream.gettimeout()
    data = bytearray()
    while len(data) <= MAX_MESSAGE:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise TimeoutError("message timed out")
        stream.settimeout(remaining)
        chunk = stream.recv(min(65536, MAX_MESSAGE + 1 - len(data)))
        if not chunk:
            break
        data.extend(chunk)
        if b"\n" in chunk:
            if len(data) <= MAX_MESSAGE and data.endswith(b"\n"):
                return json.loads(data)
            break
    raise ValueError("invalid message size or framing")


def send(stream, message):
    stream.sendall(json.dumps(message).encode() + b"\n")


def serve(binary):
    if (
        os.environ.get("LISTEN_PID") != str(os.getpid())
        or os.getenv("LISTEN_FDS") != "1"
    ):
        raise RuntimeError("requires systemd socket activation")
    listener = socket.socket(fileno=3)
    listener.settimeout(CLEANUP_INTERVAL)
    broker = Broker(binary, os.stat(SOCKET).st_uid)
    while True:
        try:
            broker.cleanup()
        except ERRORS as exc:
            if not broker.unverified:
                raise
            # Restarting here would lose the generation needed for rollback.
            print(f"steam-sdr: retrying installation check: {exc}", file=sys.stderr)
            time.sleep(CLEANUP_INTERVAL)
            continue
        try:
            conn, _ = listener.accept()
        except TimeoutError:
            if broker.idle():
                return
            continue
        with conn:
            conn.settimeout(3)
            try:
                peer = struct.unpack(
                    "iII", conn.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12)
                )
                reply = {"ok": broker.process(peer, receive(conn))}
            except ERRORS as e:
                reply = {"error": str(e)}
            try:
                send(conn, reply)
            except OSError:
                pass


def exchange(request):
    with socket.socket(socket.AF_UNIX) as stream:
        stream.settimeout(25)
        stream.connect(SOCKET)
        send(stream, request)
        reply = receive(stream)
    if "error" in reply:
        raise RuntimeError(reply["error"])
    return reply["ok"]


def address_limit_error(ips):
    if len(ips) > MAX_ADDRESSES:
        return f"cannot install {len(ips)} addresses, limit is {MAX_ADDRESSES}"


def control(op, app):
    request = {"op": op, "app": app}
    if op in ("start", "block", "refresh"):
        # Charge preparation to the same budget and leave a second for submission.
        deadline = time.monotonic() + UPDATE_TTL - 1
        request["token"] = exchange({**request, "prepare": True})
        request["ips"] = fetch(app, deadline)
        if error := address_limit_error(request["ips"]):
            raise ValueError(error)
    print(exchange(request), flush=True)


def main(args):
    if not args or args[0] in ("help", "-h", "--help"):
        print(USAGE, end="")
        return
    op, *command = args
    if op == "_serve" and len(command) == 1:
        return serve(command[0])
    if op == "_fetch" and len(command) == 1:
        print(json.dumps(download(app_id(command[0]))))
        return
    app = app_id(os.environ.get("APPID") or "730")
    if op == "run" and command:
        if os.geteuid() == 0:
            raise ValueError("launch as the Steam desktop user, without sudo")
        # Use a scope to preserve the Steam environment and command argument boundaries.
        runner = os.environ.pop("STEAM_SDR_RUNNER", "systemd-run")
        os.execvp(
            runner,
            [
                "systemd-run",
                "--user",
                "--scope",
                "--collect",
                "--quiet",
                "--expand-environment=no",
                "--slice=app.slice",
                f"--unit={scope_name(app)}",
                "--",
                sys.executable,
                "-I",
                __file__,
                "_start",
                *command,
            ],
        )
    elif op == "_start" and command:
        control("start", app)
        os.environ.pop("STEAM_SDR_ALLOWED_POPS", None)
        os.execvp(command[0], command)
    elif op == "ips" and not command:
        ips = fetch(app, time.monotonic() + UPDATE_TTL)
        if error := address_limit_error(ips):
            print(f"steam-sdr: {error}", file=sys.stderr)
        print(*ips, sep="\n")
    elif op in ("block", "refresh", "unblock", "status") and not command:
        control(op, app)
    else:
        raise ValueError(USAGE)


if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except ERRORS as exc:
        sys.exit(f"steam-sdr: {exc}")
