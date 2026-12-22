{ pkgs }:
let
  feed =
    suffix:
    pkgs.writeText "relays-${suffix}.json" ''
      {"pops": {
        "mad": {"relays": [{"ipv4": "192.0.2.1"}]},
        "other": {"relays": [{"ipv4": "192.0.2.${suffix}", "ipv6": "2001:db8::${suffix}"}]}
      }}
    '';
  probe = pkgs.writeText "probe.py" ''
    from pathlib import Path
    import signal
    import socket
    import sys
    import time

    def check_delivery(blocked=None):
        for family, prefix in [(socket.AF_INET, "192.0.2."), (socket.AF_INET6, "2001:db8::")]:
            for suffix in (2, 3):
                address = prefix + str(suffix)
                with (socket.socket(family, socket.SOCK_DGRAM) as receiver,
                      socket.socket(family, socket.SOCK_DGRAM) as sender):
                    receiver.bind((address, 0))
                    receiver.settimeout(1)
                    try:
                        sender.sendto(b"probe", receiver.getsockname())
                    except PermissionError:
                        # A local output drop can also signal EPERM to the sender.
                        if suffix != blocked:
                            raise
                    try:
                        data = receiver.recv(16)
                    except TimeoutError:
                        data = None
                    expected = None if suffix == blocked else b"probe"
                    assert data == expected, (address, data, expected)

    if sys.argv[1] == "outside":
        check_delivery()
    else:
        check_delivery(2)
        Path("/tmp/checked-2").touch()
        while not Path("/tmp/refreshed").exists():
            time.sleep(0.1)
        check_delivery(3)
        Path("/tmp/checked-3").touch()
        signal.pause()
  '';
in
pkgs.testers.runNixOSTest {
  name = "steam-sdr-runtime";
  requiredFeatures.kvm = false;
  nodes.machine = {
    imports = [ ../scripts/steam-sdr.nix ];
    services.steam-sdr.player = "player";
    users.users.player = {
      isNormalUser = true;
      uid = 1000;
      linger = true;
    };
  };

  testScript = ''
    from datetime import timedelta
    import re

    machine.start()
    machine.wait_for_unit("user@1000.service")
    machine.wait_for_unit("steam-sdr.socket")
    machine.fail("systemctl is-active steam-sdr.service")
    player = "runuser -u player -- env XDG_RUNTIME_DIR=/run/user/1000 "
    table = "nft list table inet steam_sdr_1000_730"

    # Both targets are local so delivery needs neither a network nor live relays.
    for suffix in (2, 3):
        machine.succeed(f"ip addr add 192.0.2.{suffix}/32 dev lo")
        machine.succeed(f"ip -6 addr add 2001:db8::{suffix}/128 dev lo nodad")
    probe = "${pkgs.python3}/bin/python3 ${probe}"

    def check_scope(blocked: int) -> None:
        machine.wait_until_succeeds(f"test -f /tmp/checked-{blocked} || (cat /tmp/game.log; exit 1)",
                                    timeout=timedelta(seconds=60))
        # The same player outside the game must reach all four destinations.
        machine.succeed(player + probe + " outside")
        status = machine.succeed(player + "steam-sdr status")
        assert "steam-sdr-730.scope" in status, status
        assert re.findall(r"counter packets (\d+)", status) == ["1", "1"], status

    machine.succeed(player + "SDR_URL=file://${feed "2"} steam-sdr run " + probe
                    + " inside </dev/null >/tmp/game.log 2>&1 &")
    before = machine.wait_until_succeeds(table, timeout=timedelta(seconds=60))
    machine.succeed("systemctl is-active steam-sdr.service")
    assert "192.0.2.2" in before and "2001:db8::2" in before, before
    check_scope(2)

    machine.succeed(player + "SDR_URL=file://${feed "3"} steam-sdr refresh")
    after = machine.succeed(table)
    assert "192.0.2.3" in after and "2001:db8::3" in after, after
    assert "192.0.2.2" not in after and "2001:db8::2" not in after, after
    machine.succeed("touch /tmp/refreshed")
    check_scope(3)

    # A live game's block must leave an unrelated table intact.
    machine.succeed(player + "steam-sdr unblock")
    machine.succeed("nft create table inet steam_sdr_1000_730")
    machine.succeed("nft add chain inet steam_sdr_1000_730 sentinel")
    untouched = machine.succeed(table)
    machine.fail(player + "SDR_URL=file://${feed "2"} steam-sdr block")
    assert machine.succeed(table) == untouched

    machine.succeed("nft delete table inet steam_sdr_1000_730")
    machine.succeed(player + "SDR_URL=file://${feed "2"} steam-sdr block")
    machine.succeed(player + "systemctl --user stop steam-sdr-730.scope")
    machine.wait_until_fails(table, timeout=timedelta(seconds=30))
    machine.succeed("systemctl is-active steam-sdr.socket")

    # An unrelated table with the same name must survive explicit cleanup.
    machine.succeed("nft create table inet steam_sdr_1000_730")
    assert "filtering unknown" in machine.succeed(player + "steam-sdr status")
    assert "unmarked table" in machine.fail(player + "steam-sdr unblock 2>&1")
    machine.succeed(table)
  '';
}
