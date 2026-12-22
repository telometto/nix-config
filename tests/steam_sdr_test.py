"""Offline Steam SDR regression tests. No systemd or firewall access required."""

import errno
import importlib.util
from io import BytesIO
import json
import os
from pathlib import Path
import socket
import struct
import subprocess
import tempfile
import threading
import unittest
from unittest.mock import MagicMock, Mock, call, patch

SCRIPT = Path(__file__).resolve().parents[1] / "scripts/steam-sdr.py"
spec = importlib.util.spec_from_file_location("steam_sdr", SCRIPT)
sdr = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sdr)


class FeedTests(unittest.TestCase):
    @patch.dict(os.environ, {"STEAM_SDR_ALLOWED_POPS": "lhr"})
    def test_shared_relay_and_both_families(self):
        pops = {
            "lhr": {"relays": [{"ipv4": "192.0.2.1"}]},
            "other": {
                "relays": [
                    {"ipv4": "192.0.2.1"},
                    {"ipv4": "192.0.2.2", "ipv6": "2001:db8::1"},
                ]
            },
        }
        self.assertEqual(
            sdr.parse_feed(json.dumps({"pops": pops})), ["192.0.2.2", "2001:db8::1"]
        )
        for invalid in ("2001:db8::1", "::ffff:192.0.2.3"):
            pops["other"]["relays"] = [{"ipv4": invalid}]
            with self.assertRaisesRegex(ValueError, "invalid ipv4"):
                sdr.parse_feed(json.dumps({"pops": pops}))

    @patch.dict(os.environ, {"STEAM_SDR_ALLOWED_POPS": "mad"})
    def test_mapped_ipv4_shares_the_native_destination(self):
        native = {"ipv4": "192.0.2.1"}
        mapped = {"ipv6": "::ffff:192.0.2.1"}
        for allowed, shared in ((native, mapped), (mapped, native)):
            with self.subTest(allowed=allowed):
                pops = {
                    "mad": {"relays": [allowed]},
                    "other": {"relays": [shared, {"ipv6": "::ffff:192.0.2.3"}]},
                }
                self.assertEqual(
                    sdr.parse_feed(json.dumps({"pops": pops})), ["192.0.2.3"]
                )

    def test_preview_warns_only_above_install_limit_after_shared_relays(self):
        shared = {"ipv4": "198.51.100.1"}
        relays = [{"ipv6": f"2001:db8::{i:x}"} for i in range(4095)]
        relays.extend([shared, relays[0], {"ipv4": "192.0.2.1"}])
        pops = {"mad": {"relays": [shared]}, "other": {"relays": relays}}
        with tempfile.TemporaryDirectory() as directory:
            feed = Path(directory) / "feed.json"
            for size in (4096, 4097):
                feed.write_text(json.dumps({"pops": pops}))
                result = subprocess.run(
                    [sdr.sys.executable, "-IB", str(SCRIPT), "ips"],
                    env={"SDR_URL": feed.as_uri(), "STEAM_SDR_ALLOWED_POPS": "mad"},
                    capture_output=True,
                    text=True,
                    check=True,
                )
                ips = result.stdout.splitlines()
                self.assertEqual(len(ips), size)
                self.assertNotIn(shared["ipv4"], ips)

                def install():
                    return sdr.rules(
                        "steam_sdr_1000_730",
                        sdr.scope(1000, "730"),
                        1,
                        1000,
                        ips,
                        "0123456789abcdef",
                    )

                if size == 4096:
                    self.assertEqual(result.stderr, "")
                    install()
                    relays.append({"ipv4": "192.0.2.2"})
                else:
                    self.assertIn("4096", result.stderr)
                    with self.assertRaisesRegex(ValueError, "address count"):
                        install()

    def test_refresh_requires_both_allowed_and_blocked_relays(self):
        pops = {
            "mad": {"relays": [{"ipv4": "192.0.2.1"}]},
            "lhr": {"relays": [{"ipv4": "192.0.2.2"}]},
        }
        with tempfile.TemporaryDirectory() as directory:
            feed = Path(directory) / "feed.json"
            feed.write_text(json.dumps({"pops": pops}))
            self.enterContext(patch.dict(os.environ, SDR_URL=feed.as_uri()))
            request = {"op": "refresh", "app": "730"}
            prepare = {**request, "prepare": True}
            for allowed in ("missing", "mad lhr"):
                with (
                    self.subTest(allowed=allowed),
                    patch.dict(os.environ, STEAM_SDR_ALLOWED_POPS=allowed),
                    patch.object(sdr, "exchange", return_value="ready") as exchange,
                ):
                    with self.assertRaisesRegex(RuntimeError, "refusing update"):
                        sdr.control("refresh", "730")
                    exchange.assert_called_once_with(prepare)

            with (
                patch.dict(os.environ, STEAM_SDR_ALLOWED_POPS="mad missing"),
                patch.object(sdr, "exchange", return_value="ready") as exchange,
                patch("sys.stdout"),
            ):
                sdr.control("refresh", "730")
            submit = {**request, "token": "ready", "ips": ["192.0.2.2"]}
            self.assertEqual(exchange.call_args_list, [call(prepare), call(submit)])

    @patch.dict(os.environ, {"STEAM_SDR_ALLOWED_POPS": "mad"})
    def test_refresh_only_submits_installable_blocklists(self):
        shared = {"ipv4": "192.0.2.1"}
        relays = [{"ipv6": f"2001:db8::{i:x}"} for i in range(4096)]
        relays.extend([shared, relays[0]])
        pops = {"mad": {"relays": [shared]}, "other": {"relays": relays}}
        with tempfile.TemporaryDirectory() as directory:
            feed = Path(directory) / "feed.json"
            self.enterContext(patch.dict(os.environ, {"SDR_URL": feed.as_uri()}))
            feed.write_text(json.dumps({"pops": pops}))
            with patch.object(sdr, "exchange", return_value="ready") as exchange:
                with patch("sys.stdout"):
                    sdr.control("refresh", "730")
                self.assertEqual(len(exchange.call_args.args[0]["ips"]), 4096)

            relays.append({"ipv4": "192.0.2.2"})
            feed.write_text(json.dumps({"pops": pops}))
            with (
                patch.object(sdr, "exchange", return_value="ready") as exchange,
                self.assertRaisesRegex(
                    ValueError, "cannot install 4097 addresses, limit is 4096"
                ),
            ):
                sdr.control("refresh", "730")
            exchange.assert_called_once_with(
                {"op": "refresh", "app": "730", "prepare": True}
            )

    def test_trickling_feed_cannot_outlive_update(self):
        with tempfile.TemporaryDirectory() as directory:
            feed = Path(directory) / "feed"
            os.mkfifo(feed)
            self.enterContext(patch.dict(os.environ, {"SDR_URL": feed.as_uri()}))
            # Keep the pipe open and deliver bytes faster than the read timeout.
            with feed.open("r+b", buffering=0) as pipe:
                stop = threading.Event()

                def trickle():
                    for _ in range(100):
                        if stop.wait(0.02):
                            return
                        pipe.write(b" ")
                    pipe.close()

                writer = threading.Thread(target=trickle)
                writer.start()
                try:
                    with (
                        patch.object(sdr, "UPDATE_TTL", 1.5),
                        patch.object(sdr, "exchange", return_value="ready") as exchange,
                        self.assertRaisesRegex(TimeoutError, "download"),
                    ):
                        sdr.control("refresh", "730")
                    exchange.assert_called_once_with(
                        {"op": "refresh", "app": "730", "prepare": True}
                    )
                finally:
                    stop.set()
                    writer.join()

    def test_slow_preparation_leaves_no_download_budget(self):
        with (
            patch.object(sdr.time, "monotonic", side_effect=[0, 31]),
            patch.object(sdr, "exchange", return_value="ready"),
            patch.object(sdr.subprocess, "run") as worker,
            self.assertRaisesRegex(TimeoutError, "download"),
        ):
            sdr.control("start", "730")
        worker.assert_not_called()

    def test_redirect_must_stay_https(self):
        with self.assertRaisesRegex(ValueError, "insecure redirect"):
            sdr.HTTPSRedirect().redirect_request(
                None, None, 302, "", {}, "http://example.org/"
            )

    def test_total_frame_deadline(self):
        stream = Mock()
        stream.gettimeout.return_value = 3
        stream.recv.side_effect = [b"{", b"}", b"\n"]
        with patch.object(sdr.time, "monotonic", side_effect=[0, 1, 2, 4]):
            with self.assertRaises(TimeoutError):
                sdr.receive(stream)

    def round_trip(self, message):
        data = BytesIO()
        stream = Mock()
        stream.gettimeout.return_value = 3
        stream.sendall.side_effect = data.write
        stream.recv.side_effect = data.read
        sdr.send(stream, message)
        data.seek(0)
        return sdr.receive(stream)

    def test_maximum_ipv6_refresh_fits_one_frame(self):
        message = {
            "op": "refresh",
            "app": "4294967295",
            "token": "a" * 32,
            "ips": [
                f"2001:db8f:1111:2222:3333:4444:5555:{0x1000 + i:x}"
                for i in range(sdr.MAX_ADDRESSES)
            ],
        }
        self.assertEqual(self.round_trip(message), message)

    def test_frame_one_byte_over_limit_is_rejected(self):
        # The JSON quotes fill the remaining two bytes before the newline.
        with self.assertRaisesRegex(ValueError, "invalid message size"):
            self.round_trip("x" * (sdr.MAX_MESSAGE - 2))

    def test_socket_framing(self):
        left, right = socket.socketpair()
        with left, right:
            right.settimeout(1)
            sdr.send(left, {"app": "730"})
            self.assertEqual(sdr.receive(right), {"app": "730"})
            left.sendall(b"{}")
            left.shutdown(socket.SHUT_WR)
            with self.assertRaises(ValueError):
                sdr.receive(right)


class RuleTests(unittest.TestCase):
    def test_scoped_output_rules_for_each_address_family(self):
        uid = 1234
        match = (
            f'meta skuid {uid} socket cgroupv2 level 5 "user.slice/user-{uid}.slice/'
            f'user@{uid}.service/app.slice/steam-sdr-570.scope"'
        )
        v4 = "set v4 { type ipv4_addr; elements = { 192.0.2.1, 192.0.2.2 }; }"
        v6 = "set v6 { type ipv6_addr; elements = { 2001:db8::1 }; }"
        drop4 = f"{match} ip daddr @v4 counter drop"
        drop6 = f"{match} ip6 daddr @v6 counter drop"
        ipv4 = ["192.0.2.2", "192.0.2.1", "192.0.2.2"]
        ipv6 = ["2001:db8::1"]
        for ips, sets, drops in (
            (ipv4, [v4], [drop4]),
            (["::ffff:192.0.2.2", "::ffff:192.0.2.1", "192.0.2.1"], [v4], [drop4]),
            (ipv6, [v6], [drop6]),
            (ipv4 + ipv6, [v4, v6], [drop4, drop6]),
        ):
            with self.subTest(ips=ips):
                script = sdr.rules(
                    "steam_sdr_1234_570",
                    sdr.scope(uid, "570"),
                    987,
                    uid,
                    ips,
                    "0123456789abcdef",
                )
                self.assertEqual(
                    [line.strip() for line in script.splitlines()],
                    [
                        "create table inet steam_sdr_1234_570 {",
                        'comment "steam-sdr:987:0123456789abcdef";',
                        *sets,
                        "chain output {",
                        "type filter hook output priority -5; policy accept;",
                        *drops,
                        "}",
                        "}",
                    ],
                )


class LaunchTests(unittest.TestCase):
    def setUp(self):
        self.enterContext(patch.dict(sdr.os.environ, {"APPID": "570"}))
        self.enterContext(patch.object(sdr.os, "geteuid", return_value=1000))
        self.calls = Mock()
        self.enterContext(patch.object(sdr, "control", self.calls.control))
        self.enterContext(patch.object(sdr.os, "execvp", self.calls.execvp))

    def test_run_preserves_arguments_and_filters_before_exec(self):
        command = ["game binary", "--title", "two words", "$HOME", ""]
        sdr.main(["run", *command])
        runner_args = self.calls.execvp.call_args.args[1]
        separator = runner_args.index("--")
        options = runner_args[:separator]
        self.assertIn("--user", options)
        self.assertIn("--scope", options)
        self.assertIn("--slice=app.slice", options)
        self.assertIn("--unit=steam-sdr-570.scope", options)
        self.assertIn("--expand-environment=no", options)
        start = runner_args[separator + 1 :]
        self.assertEqual(
            start, [sdr.sys.executable, "-I", str(SCRIPT), "_start", *command]
        )

        self.calls.reset_mock()
        sdr.main(start[3:])
        self.assertEqual(
            self.calls.mock_calls,
            [call.control("start", "570"), call.execvp("game binary", command)],
        )

    def test_failed_start_never_executes_game(self):
        self.calls.control.side_effect = RuntimeError("setup failed")
        with self.assertRaisesRegex(RuntimeError, "setup failed"):
            sdr.main(["_start", "game"])
        self.calls.execvp.assert_not_called()


class BrokerTests(unittest.TestCase):
    peer = (101, 1000, 100)
    name = "steam_sdr_1000_730"

    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.enterContext(patch.object(sdr, "CGROUP", Path(directory.name)))
        self.path = sdr.scope(1000, "730")
        self.populate()
        self.tables = []
        self.next_handle = 42
        self.nft = self.enterContext(
            patch.object(sdr, "nft", side_effect=self.firewall)
        )
        self.broker = sdr.Broker("nft", 1000)

    def populate(self, app="730"):
        path = sdr.scope(1000, app)
        path.mkdir(parents=True)
        (path / "cgroup.events").write_text("populated 1\n")
        (path / "cgroup.procs").write_text("101\n")

    def firewall(self, binary, script, *options):
        if script == "list tables inet\n":
            self.assertIn("-j", options)
            return json.dumps({"nftables": self.tables})
        if script.startswith("list chain inet "):
            name = script.split()[3]
            if not any(t["table"]["name"] == name for t in self.tables):
                raise RuntimeError("missing table")
            return "counter packets 0 bytes 0"
        tables = self.tables.copy()
        if script.startswith(
            ("destroy table inet handle ", "delete table inet handle ")
        ):
            removal, _, script = script.partition("\n")
            handle = int(removal.split()[-1])
            tables = [t for t in tables if t["table"]["handle"] != handle]
            if removal.startswith("delete ") and len(tables) == len(self.tables):
                raise RuntimeError("missing table handle")
        if script:
            self.assertTrue(script.startswith("create table inet "), script)
            create, comment, *_ = script.splitlines()
            name = create.split()[3]
            if any(t["table"]["name"] == name for t in tables):
                raise RuntimeError("table already exists")
            tables.append(
                {
                    "table": {
                        "family": "inet",
                        "name": name,
                        "handle": self.next_handle,
                        "comment": comment.split('"')[1],
                    }
                }
            )
            self.next_handle += 1
        self.tables = tables

    def request(self, op, app="730", **fields):
        return self.broker.process(self.peer, {"app": app, "op": op, **fields})

    def update(self, op="refresh", app="730"):
        token = self.request(op, app=app, prepare=True)
        return dict(op=op, app=app, token=token, ips=["192.0.2.1"])

    def start_game(self, app):
        self.populate(app)
        self.request(**self.update("start", app))

    def test_refresh_replaces_only_one_game_in_one_batch(self):
        self.request(**self.update("start"))
        self.start_game("570")
        other = self.tables[1]
        self.nft.reset_mock()
        self.request(**self.update())
        writes = [
            call.args[1]
            for call in self.nft.call_args_list
            if not call.args[1].startswith("list ")
        ]
        self.assertEqual(len(writes), 1)
        self.assertTrue(
            writes[0].startswith(
                "delete table inet handle 42\ncreate table inet steam_sdr_1000_730 {\n"
            )
        )
        self.assertIn(other, self.tables)
        self.assertEqual(len(self.tables), 2)

    def test_refresh_rejects_restored_previous_rules_for_same_scope(self):
        self.request(**self.update("start"))
        previous = self.tables[0]
        update = self.update()
        update["ips"].append("192.0.2.2")

        def restore_after_write(binary, script, *options):
            result = self.firewall(binary, script, *options)
            if script.startswith("delete table"):
                previous["table"]["handle"] = self.next_handle
                self.tables = [previous]
            return result

        self.nft.side_effect = restore_after_write
        with self.assertRaisesRegex(RuntimeError, "verified"):
            self.request(**update)
        self.assertIn(self.name, self.broker.live)

    def restore_after_unblocking_other_game(self):
        self.request(**self.update("start"))
        self.start_game("570")
        restored = self.tables.pop(0)
        self.request("unblock", app="570")
        self.assertFalse(self.broker.live)
        self.tables.append(restored)

    def test_status_retains_restored_game_for_cleanup(self):
        self.restore_after_unblocking_other_game()
        self.assertIn("counter", self.request("status"))
        (self.path / "cgroup.events").write_text("populated 0\n")
        self.broker.cleanup()
        self.assertFalse(self.tables)

    def test_idle_rechecks_for_restored_games_without_status(self):
        self.restore_after_unblocking_other_game()
        self.assertFalse(self.broker.idle())
        (self.path / "cgroup.events").write_text("populated 0\n")
        self.broker.cleanup()
        self.assertFalse(self.tables)
        self.assertTrue(self.broker.idle())

    def test_cleanup_rediscovers_exited_game_while_another_is_active(self):
        self.request(**self.update("start"))
        self.start_game("570")
        restored = self.tables.pop(0)
        self.request("status", app="570")
        active = self.tables.copy()
        pending = self.update(app="570")
        self.tables.append(restored)
        (self.path / "cgroup.events").write_text("populated 0\n")

        now = sdr.time.monotonic()
        with patch.object(sdr.time, "monotonic", return_value=now + 3):
            self.broker.cleanup()
            self.assertEqual(self.tables, active)
            self.request(**pending)

    def test_game_limit_allows_refresh_and_unblock_at_capacity(self):
        self.request(**self.update("start"))
        for app in ("1", "2", "3"):
            self.start_game(app)
        with self.assertRaisesRegex(ValueError, "limit"):
            self.start_game("4")
        self.request(**self.update())
        self.assertEqual(len(self.tables), 4)
        self.request("unblock")
        self.request(**self.update("start", "4"))
        self.assertEqual(len(self.tables), 4)

    def test_refresh_cannot_recreate_game_when_reload_takes_its_slot(self):
        for app in ("1", "2", "3", "4"):
            self.start_game(app)
        restored = self.tables.copy()
        self.tables.pop()
        self.request(**self.update("start"))

        def restore_before_write(binary, script, *options):
            if "create table" in script:
                restored[-1]["table"]["handle"] = self.next_handle
                self.next_handle += 1
                self.tables = restored.copy()
            return self.firewall(binary, script, *options)

        self.nft.side_effect = restore_before_write
        with self.assertRaisesRegex(RuntimeError, "missing table handle"):
            self.request(**self.update())
        self.broker.cleanup()
        self.assertEqual(self.tables, restored)

    def test_first_launch_reclaims_stale_table_restored_after_cleanup(self):
        self.request(**self.update("start"))
        for app in ("1", "2", "3"):
            self.start_game(app)
        restored = self.tables.pop(0)
        self.request("status", app="1")
        active = self.tables.copy()
        self.populate("4")
        launch = self.update("start", "4")
        self.broker.cleanup()
        self.tables.append(restored)
        (self.path / "cgroup.events").write_text("populated 0\n")

        self.request(**launch)
        self.assertEqual(self.tables[:-1], active)
        self.assertEqual(self.tables[-1]["table"]["name"], "steam_sdr_1000_4")

    def test_limit_counts_restored_tables_during_download(self):
        for app in ("1", "2", "3", "4"):
            self.start_game(app)
        restored = self.tables.pop()
        self.broker = sdr.Broker("nft", 1000)
        pending = self.update()
        self.tables.append(restored)
        with self.assertRaisesRegex(ValueError, "limit"):
            self.request(**pending)
        self.assertEqual(len(self.tables), 4)

    def restore_fourth_game_during_install(self):
        for app in ("1", "2", "3", "4"):
            self.start_game(app)
        restored = self.tables.pop()

        def reload_on_create(binary, script, *options):
            if script.startswith("create table inet "):
                restored["table"]["handle"] = self.next_handle
                self.next_handle += 1
                self.tables.append(restored)
            return self.firewall(binary, script, *options)

        self.nft.side_effect = reload_on_create

    def test_limit_rolls_back_only_new_game_when_reload_fills_last_slot(self):
        self.restore_fourth_game_during_install()
        with self.assertRaisesRegex(ValueError, "limit"):
            self.request(**self.update("start"))
        self.assertEqual(
            [t["table"]["name"] for t in self.tables],
            [f"steam_sdr_1000_{app}" for app in ("1", "2", "3", "4")],
        )
        self.request(**self.update(app="4"))

    def fail_install_at_capacity(self, fault, failures=1):
        self.request(**self.update("start"))
        self.request("unblock")
        self.restore_fourth_game_during_install()
        reload_on_create = self.nft.side_effect

        def interrupt(binary, script, *options):
            nonlocal failures
            result = reload_on_create(binary, script, *options)
            if failures and len(self.tables) == 5 and script.startswith(fault):
                failures -= 1
                if not failures:
                    self.nft.side_effect = self.firewall
                if fault == "create table":
                    raise subprocess.TimeoutExpired("nft", 10)
                raise RuntimeError("readback failed")
            return result

        self.nft.side_effect = interrupt

    def interrupt_block_at_capacity(self, fault):
        self.fail_install_at_capacity(fault)
        error = subprocess.TimeoutExpired if fault == "create table" else RuntimeError
        with self.assertRaises(error):
            self.request(**self.update("block"))

    def test_timeout_after_commit_rolls_back_only_new_game(self):
        self.interrupt_block_at_capacity("create table")
        self.broker.cleanup()
        self.assertEqual(
            [t["table"]["name"] for t in self.tables],
            [f"steam_sdr_1000_{app}" for app in ("1", "2", "3", "4")],
        )

    def test_failed_readback_retries_capacity_check(self):
        self.interrupt_block_at_capacity("list tables")
        self.broker.cleanup()
        self.assertEqual(
            [t["table"]["name"] for t in self.tables],
            [f"steam_sdr_1000_{app}" for app in ("1", "2", "3", "4")],
        )

    def test_serve_retries_failed_cleanup_before_next_accept(self):
        # Fail both the install readback and the first cleanup scan.
        self.fail_install_at_capacity("list tables", failures=2)
        listener = Mock()

        def connection(**fields):
            conn = MagicMock()
            conn.getsockopt.return_value = struct.pack("iII", *self.peer)
            conn.gettimeout.return_value = 3
            request = {"op": "block", "app": "730", **fields}
            conn.recv.return_value = json.dumps(request).encode() + b"\n"
            return conn

        def clients():
            prepare = connection(prepare=True)
            yield prepare, None
            token = json.loads(prepare.sendall.call_args.args[0])["ok"]
            install = connection(token=token, ips=["192.0.2.1"])
            yield install, None
            reply = json.loads(install.sendall.call_args.args[0])
            self.assertEqual(reply, {"error": "readback failed"})
            self.assertEqual(
                [t["table"]["name"] for t in self.tables],
                [f"steam_sdr_1000_{app}" for app in ("1", "2", "3", "4")],
            )

        listener.accept.side_effect = clients()
        with (
            patch.dict(os.environ, LISTEN_PID=str(os.getpid()), LISTEN_FDS="1"),
            patch.object(sdr.socket, "socket", return_value=listener),
            patch.object(sdr, "os", wraps=os) as system,
            patch.object(sdr.time, "sleep") as sleep,
            patch.object(sdr.sys, "stderr"),
            self.assertRaises(StopIteration),
        ):
            system.stat.return_value = Mock(st_uid=self.peer[1])
            sdr.serve("nft")
        sleep.assert_called_once()

    def test_deferred_rollback_spares_replacement_generation(self):
        self.interrupt_block_at_capacity("list tables")
        replacement = f"steam-sdr:{self.path.stat().st_ino}:0123456789abcdef"
        self.tables[-1]["table"].update(handle=self.next_handle, comment=replacement)
        self.broker.cleanup()
        self.assertEqual(self.tables[-1]["table"]["comment"], replacement)

    def test_deferred_rollback_reclaims_stale_restore_first(self):
        self.interrupt_block_at_capacity("list tables")
        (sdr.scope(1000, "4") / "cgroup.events").write_text("populated 0\n")
        self.broker.cleanup()
        self.assertEqual(len(self.tables), 4)
        self.assertEqual(self.tables[-1]["table"]["name"], self.name)

    def test_restored_previous_scope_does_not_grant_a_fifth_slot(self):
        self.request(**self.update("start"))
        previous = self.tables.pop()
        self.path.rename(self.path.with_name("previous.scope"))
        self.populate()
        for app in ("1", "2", "3", "4"):
            self.start_game(app)
        active = self.tables.copy()
        self.tables.append(previous)
        with self.assertRaisesRegex(ValueError, "limit"):
            self.request(**self.update("start"))
        self.assertEqual(self.tables, active)

    def test_stale_restore_at_install_frees_slot_for_new_game(self):
        self.restore_fourth_game_during_install()
        (sdr.scope(1000, "4") / "cgroup.events").write_text("populated 0\n")
        self.request(**self.update("start"))
        self.assertEqual(
            [t["table"]["name"] for t in self.tables],
            ["steam_sdr_1000_1", "steam_sdr_1000_2", "steam_sdr_1000_3", self.name],
        )

    def test_launch_keeps_new_game_when_a_slot_opens_before_rollback(self):
        self.restore_fourth_game_during_install()
        reload_on_create = self.nft.side_effect

        def free_slot_after_readback(binary, script, *options):
            result = reload_on_create(binary, script, *options)
            if script.startswith("list tables") and len(self.tables) == 5:
                self.tables.pop(3)  # The restored game disappears after the scan.
            return result

        self.nft.side_effect = free_slot_after_readback
        self.request(**self.update("start"))
        self.assertEqual(
            [t["table"]["name"] for t in self.tables],
            ["steam_sdr_1000_1", "steam_sdr_1000_2", "steam_sdr_1000_3", self.name],
        )

    def test_limit_rollback_spares_another_generation_of_the_same_scope(self):
        self.restore_fourth_game_during_install()
        reload_on_create = self.nft.side_effect
        replacement = f"steam-sdr:{self.path.stat().st_ino}:0123456789abcdef"

        def replace_after_readback(binary, script, *options):
            result = reload_on_create(binary, script, *options)
            if script.startswith("list tables") and len(self.tables) == 5:
                table = self.tables[-1]["table"]
                if table["comment"] != replacement:
                    table.update(handle=self.next_handle, comment=replacement)
                    self.next_handle += 1
            return result

        self.nft.side_effect = replace_after_readback
        with self.assertRaisesRegex(ValueError, "limit"):
            self.request(**self.update("start"))
        self.assertEqual(self.tables[-1]["table"]["comment"], replacement)

    def test_unblock_after_reload_uses_restored_handle(self):
        self.request(**self.update("start"))
        self.tables[0]["table"]["handle"] = 43
        self.tables.append(
            {"table": {"family": "inet", "name": "unrelated", "handle": 42}}
        )
        self.broker.cleanup()
        self.request("unblock")
        self.assertEqual([t["table"]["name"] for t in self.tables], ["unrelated"])

    def test_cleanup_after_reload_removes_restored_table_on_exit(self):
        self.request(**self.update("start"))
        self.tables[0]["table"]["handle"] = 43
        (self.path / "cgroup.events").write_text("populated 0\n")
        self.broker.cleanup()
        self.assertFalse(self.tables)

    def test_cleanup_retries_reloaded_table_without_losing_other_refresh(self):
        self.request(**self.update("start"))
        self.start_game("570")
        pending = self.update(app="570")
        (self.path / "cgroup.events").write_text("populated 0\n")

        def reload_on_destroy(binary, script, *options):
            if script.startswith("destroy table inet handle 42\n"):
                self.tables[0]["table"]["handle"] = self.next_handle
                self.next_handle += 1
            return self.firewall(binary, script, *options)

        self.nft.side_effect = reload_on_destroy
        self.broker.cleanup()
        self.assertEqual(
            [t["table"]["name"] for t in self.tables], ["steam_sdr_1000_570"]
        )
        self.request(**pending)

    def test_repeated_reloads_defer_cleanup_until_next_pass(self):
        self.request(**self.update("start"))
        (self.path / "cgroup.events").write_text("populated 0\n")

        def reload_on_destroy(binary, script, *options):
            if script.startswith("destroy table"):
                self.assertLess(self.next_handle, 45, "cleanup kept retrying")
                self.tables[0]["table"]["handle"] = self.next_handle
                self.next_handle += 1
            return self.firewall(binary, script, *options)

        self.nft.side_effect = reload_on_destroy
        self.broker.cleanup()
        self.assertFalse(self.broker.idle())
        self.nft.side_effect = self.firewall
        self.broker.cleanup()
        self.assertFalse(self.tables)

    def test_cleanup_propagates_firewall_failures(self):
        self.request(**self.update("start"))
        (self.path / "cgroup.events").write_text("populated 0\n")

        def fail_destroy(binary, script, *options):
            if script.startswith("destroy table"):
                raise RuntimeError("nft failed")
            return self.firewall(binary, script, *options)

        self.nft.side_effect = fail_destroy
        with self.assertRaisesRegex(RuntimeError, "nft failed"):
            self.broker.cleanup()

    def test_status_reports_scope_change_on_exit_then_flush_during_scan(self):
        self.request(**self.update("start"))
        self.assertIn("counter", self.request("status"))

        def exit_then_flush(binary, script, *options):
            if script == "list tables inet\n":
                (self.path / "cgroup.events").write_text("populated 0\n")
                self.tables.clear()
            return self.firewall(binary, script, *options)

        self.nft.side_effect = exit_then_flush
        self.assertEqual(
            self.request("status"), f"{self.path.name} changed, filtering unknown"
        )
        self.nft.side_effect = self.firewall
        self.assertEqual(self.request("status"), f"{self.path.name} inactive")

    def test_status_discards_counters_from_replacement_table(self):
        self.request(**self.update("start"))

        def replace_on_read(binary, script, *options):
            if script.startswith("list chain"):
                self.tables[0]["table"].update(handle=43, comment="other owner")
                return "counter packets 7 bytes 112"
            return self.firewall(binary, script, *options)

        self.nft.side_effect = replace_on_read
        status = self.request("status")
        self.assertIn("filtering unknown", status)
        self.assertNotIn("counter", status)

    def test_status_reports_unknown_if_table_disappears_during_lookup(self):
        self.request(**self.update("start"))

        def flush_on_read(binary, script, *options):
            if script.startswith("list chain"):
                self.tables.clear()
            return self.firewall(binary, script, *options)

        self.nft.side_effect = flush_on_read
        self.assertIn("filtering unknown", self.request("status"))
        self.assertIn("filtering off", self.request("status"))

    def test_status_rechecks_scope_before_propagating_lookup_error(self):
        self.request(**self.update("start"))
        failure = RuntimeError("counter lookup failed")

        def fail_on_read(binary, script, *options):
            if script.startswith("list chain"):
                if exited:
                    (self.path / "cgroup.events").write_text("populated 0\n")
                raise failure
            return self.firewall(binary, script, *options)

        self.nft.side_effect = fail_on_read
        exited = False
        with self.assertRaises(RuntimeError) as caught:
            self.request("status")
        self.assertIs(caught.exception, failure)
        exited = True
        self.assertIn("filtering unknown", self.request("status"))

    def test_status_reports_unknown_for_table_replayed_after_relaunch(self):
        self.request(**self.update("start"))
        saved = self.tables[0]
        self.path.rename(self.path.with_name("previous.scope"))
        self.broker.cleanup()
        self.start_game("730")
        self.request("unblock")
        self.broker.cleanup()

        # A restore can resolve the reused path but keep the previous inode marker.
        saved["table"]["handle"] = self.next_handle
        self.tables.append(saved)
        status = self.request("status")
        self.assertIn("filtering unknown", status)
        self.assertNotIn("counter", status)
        self.broker.cleanup()
        self.assertFalse(self.tables)
        self.assertIn("active, filtering off", self.request("status"))

    def test_status_reports_unknown_filtering_for_unmarked_table(self):
        self.request(**self.update("start"))
        self.tables[0]["table"]["comment"] = "other owner"
        for state, populated in (("active", 1), ("inactive", 0)):
            (self.path / "cgroup.events").write_text(f"populated {populated}\n")
            status = self.request("status")
            self.assertIn(f"scope {state}", status)
            self.assertIn(f"unmarked table {self.name}", status)
            self.assertIn("filtering unknown", status)
        self.broker.cleanup()
        self.assertEqual(len(self.tables), 1)

    def test_unblock_reports_and_preserves_unmarked_replacement(self):
        self.request(**self.update("start"))
        del self.tables[0]["table"]["comment"]
        with self.assertRaisesRegex(RuntimeError, f"unmarked.*{self.name}"):
            self.request("unblock")
        self.assertEqual(len(self.tables), 1)
        self.assertTrue(self.broker.idle())

    def test_unblock_reports_unmarked_table_restored_during_removal(self):
        self.request(**self.update("start"))

        def restore_on_destroy(binary, script, *options):
            result = self.firewall(binary, script, *options)
            if script.startswith("destroy table"):
                self.tables.append(
                    {"table": {"family": "inet", "name": self.name, "handle": 43}}
                )
            return result

        self.nft.side_effect = restore_on_destroy
        with self.assertRaisesRegex(RuntimeError, "unmarked"):
            self.request("unblock")
        self.assertEqual(len(self.tables), 1)

    def test_unblock_detects_reload_during_removal_and_can_retry(self):
        self.request(**self.update("start"))

        def reload_on_destroy(binary, script, *options):
            if script.startswith("destroy table"):
                self.tables[0]["table"]["handle"] = 43
            return self.firewall(binary, script, *options)

        self.nft.side_effect = reload_on_destroy
        with self.assertRaisesRegex(RuntimeError, "removal"):
            self.request("unblock")
        self.nft.side_effect = self.firewall
        self.request("unblock")
        self.assertFalse(self.tables)

    def test_unblock_cancels_download(self):
        self.request(**self.update("start"))
        pending = self.update()
        self.request("unblock")
        with self.assertRaisesRegex(ValueError, "superseded"):
            self.request(**pending)
        self.assertFalse(self.tables)

    def test_failed_readback_reconciles_before_unblock(self):
        update = self.update()

        def fail_readback(binary, script, *options):
            if self.tables and script == "list tables inet\n":
                raise RuntimeError("readback failed")
            return self.firewall(binary, script, *options)

        self.nft.side_effect = fail_readback
        with self.assertRaisesRegex(RuntimeError, "readback failed"):
            self.request(**update)
        self.assertTrue(self.tables)
        self.nft.side_effect = self.firewall
        self.broker.cleanup()
        self.request("unblock")
        self.assertFalse(self.tables)

    def test_expired_download_does_not_change_rules(self):
        with patch.object(sdr.time, "monotonic", return_value=0):
            pending = self.update()
        with patch.object(sdr.time, "monotonic", return_value=31):
            with self.assertRaisesRegex(ValueError, "expired"):
                self.request(**pending)
        self.assertFalse(self.tables)

    def test_newer_update_wins_and_token_is_single_use(self):
        older, newer = self.update(), self.update()
        with self.assertRaises(ValueError):
            self.request(**older)
        self.request(**newer)
        with self.assertRaises(ValueError):
            self.request(**newer)

    def test_scope_reuse_during_download_and_restart(self):
        self.request(**self.update("start"))
        pending = self.update()
        self.path.rename(self.path.with_name("previous.scope"))
        self.populate()
        with self.assertRaisesRegex(ValueError, "scope changed"):
            self.request(**pending)
        self.assertIn("filtering unknown", self.request("status"))
        self.broker = sdr.Broker("nft", 1000)
        self.broker.cleanup()
        self.assertFalse(self.tables)

    def test_vanished_scope_preserves_other_games_pending_refresh(self):
        self.request(**self.update("start"))
        other = sdr.scope(1000, "570")
        other.mkdir()
        self.tables.append(
            {
                "table": {
                    "family": "inet",
                    "name": "steam_sdr_1000_570",
                    "handle": 43,
                    "comment": f"steam-sdr:{other.stat().st_ino}",
                }
            }
        )
        self.broker = sdr.Broker("nft", 1000)
        pending = self.update()
        read_text = Path.read_text

        def read_events(path):
            if path == other / "cgroup.events":
                raise OSError(errno.ENODEV, "scope disappeared")
            return read_text(path)

        self.nft.reset_mock()
        with patch.object(Path, "read_text", read_events):
            self.broker.cleanup()
        self.nft.assert_any_call("nft", "destroy table inet handle 43\n")
        self.assertEqual(list(self.broker.live), [self.name])
        self.request(**pending)

    def test_cleanup_propagates_unrelated_read_errors(self):
        self.request(**self.update("start"))
        with patch.object(
            Path, "read_text", side_effect=OSError(errno.EIO, "I/O error")
        ):
            with self.assertRaises(OSError) as error:
                self.broker.cleanup()
        self.assertEqual(error.exception.errno, errno.EIO)
        self.assertIn(self.name, self.broker.live)

    def test_exit_during_transaction_removes_new_rules(self):
        update = self.update("start")
        with patch.object(
            sdr, "active_id", side_effect=[self.path.stat().st_ino, None]
        ):
            with self.assertRaisesRegex(ValueError, "scope changed"):
                self.request(**update)
        self.assertFalse(self.tables)

    def test_recovery_counts_only_valid_app_ids_towards_capacity(self):
        for handle, app in enumerate(("4294967295", "4294967296"), start=40):
            self.populate(app)
            inode = sdr.scope(1000, app).stat().st_ino
            self.tables.append(
                {
                    "table": {
                        "family": "inet",
                        "name": f"steam_sdr_1000_{app}",
                        "handle": handle,
                        "comment": f"steam-sdr:{inode}",
                    }
                }
            )
        self.broker = sdr.Broker("nft", 1000)
        for app in ("1", "2", "3"):
            self.start_game(app)
        with self.assertRaisesRegex(ValueError, "limit"):
            self.start_game("4")
        self.request("unblock", app="4294967295")
        with self.assertRaisesRegex(ValueError, "out of range"):
            self.request("unblock", app="4294967296")
        self.assertEqual(self.tables[0]["table"]["name"], "steam_sdr_1000_4294967296")

    def test_recovery_ignores_unmarked_and_other_users_tables(self):
        self.tables = [
            {"table": {"family": "inet", "name": self.name, "handle": 20}},
            {
                "table": {
                    "family": "inet",
                    "name": "steam_sdr_1001_730",
                    "handle": 21,
                    "comment": "steam-sdr:1",
                }
            },
        ]
        self.broker = sdr.Broker("nft", 1000)
        self.broker.cleanup()
        self.assertIn("already absent", self.request("unblock", app="570"))
        self.assertEqual(len(self.tables), 2)

    def test_peer_and_launcher_must_match(self):
        with self.assertRaisesRegex(ValueError, "peer"):
            self.broker.process((101, 1001, 100), {"op": "unblock", "app": "730"})
        (self.path / "cgroup.procs").write_text("1010\n")
        with self.assertRaisesRegex(ValueError, "outside"):
            self.update("start")

    def test_bad_address_leaves_running_rules_alone(self):
        self.request(**self.update("start"))
        update = self.update()
        update["ips"] = ["fe80::1%eth0"]
        self.nft.reset_mock()
        with self.assertRaises(ValueError):
            self.request(**update)
        self.nft.assert_not_called()
        self.assertIn(self.name, self.broker.live)


if __name__ == "__main__":
    unittest.main()
