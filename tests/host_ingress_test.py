"""Run the rendered guard scripts; model the external iptables transaction seam."""

import copy
import ipaddress
import json
import os
import shlex
import subprocess
import sys
import tempfile
from pathlib import Path


def verdict(
    state,
    family,
    *,
    source=None,
    interface="tailscale0",
    destination=None,
    port=18080,
    destination_type="LOCAL",
):
    source = source or ("192.0.2.99" if family == "ip4" else "fd00:7::99")
    destination = destination or ("192.0.2.1" if family == "ip4" else "fd00:7::1")

    def walk(chain):
        for rule in state[family][chain]:
            values = {"-i": interface, "-p": "tcp", "--dport": str(port)}
            if any(
                flag in rule and rule[rule.index(flag) + 1] != value
                for flag, value in values.items()
            ):
                continue
            if any(
                flag in rule
                and ipaddress.ip_address(value)
                not in ipaddress.ip_network(rule[rule.index(flag) + 1], strict=False)
                for flag, value in (("-s", source), ("-d", destination))
            ):
                continue
            if (
                "--dst-type" in rule
                and rule[rule.index("--dst-type") + 1] != destination_type
            ):
                continue
            target = rule[rule.index("-j") + 1]
            if target in {"DROP", "RETURN"}:
                return target
            if walk(target) == "DROP":
                return "DROP"
        return "RETURN"

    # A later unconditional Tailscale-like INPUT acceptance cannot bypass DROP.
    return "DROP" if walk("PREROUTING") == "DROP" else "ACCEPT"


def external(family, tool, args):
    path = Path(os.environ["R07_STATE"])
    state = json.loads(path.read_text())
    if tool == "restore":
        if os.environ.get("R07_FAIL") == family:
            return 1
        pending = copy.deepcopy(state)
        for line in sys.stdin.read().splitlines():
            parts = shlex.split(line)
            if not parts or parts[0] in {"*raw", "COMMIT"}:
                continue
            if parts[0].startswith(":"):
                pending[family].setdefault(parts[0][1:], [])
            elif parts[0] == "-F":
                pending[family][parts[1]] = []
            elif parts[0] == "-A":
                pending[family][parts[1]].append(parts[2:])
            else:
                raise ValueError(parts)
        state = pending
    else:
        assert args[:3] == ["-w", "-t", "raw"], args
        action, chain, *rule = args[3:]
        if action == "-C":
            return int(rule not in state[family][chain])
        if action == "-I":
            state[family][chain].insert(int(rule.pop(0)) - 1, rule)
        elif action == "-D":
            if rule not in state[family][chain]:
                return 1
            state[family][chain].remove(rule)
        else:
            raise ValueError(args)
    path.write_text(json.dumps(state))
    # Every mutation, including reload intermediates, must retain denial.
    assert verdict(state, family) == "DROP"
    assert verdict(state, family, interface="lan0") == "DROP"
    return 0


def main(start, stop, rotated):
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        path = root / "state.json"
        path.write_text(
            json.dumps({family: {"PREROUTING": []} for family in ("ip4", "ip6")})
        )
        for family, prefix in (("ip4", "iptables"), ("ip6", "ip6tables")):
            for tool, name in (("command", prefix), ("restore", prefix + "-restore")):
                wrapper = root / name
                wrapper.write_text(
                    "#!/bin/sh\nexec python3 -B "
                    + shlex.quote(str(Path(__file__).absolute()))
                    + f' mock {family} {tool} "$@"\n'
                )
                wrapper.chmod(0o755)
        env = os.environ | {
            "PATH": f"{root}:{os.environ['PATH']}",
            "R07_STATE": str(path),
        }

        def run(script, failure=None):
            result = subprocess.run(
                ["bash", "-e", script],
                env=env | ({"R07_FAIL": failure} if failure else {}),
                capture_output=True,
                text=True,
            )
            assert bool(result.returncode) == bool(failure), result.stderr

        def verify(allowed=True, rotated=False):
            state = json.loads(path.read_text())
            for family, good, old in (
                ("ip4", "192.0.2.3" if rotated else "192.0.2.2", "192.0.2.2"),
                ("ip6", "fd00:7::3" if rotated else "fd00:7::2", "fd00:7::2"),
            ):
                assert verdict(state, family, source=good) == (
                    "ACCEPT" if allowed else "DROP"
                )
                if rotated:
                    assert verdict(state, family, source=old) == "DROP"
                assert verdict(state, family) == "DROP"
                assert verdict(state, family, source=good, interface="lan0") == "DROP"
                assert verdict(state, family, port=22) == "ACCEPT"
                assert verdict(state, family, destination_type="UNICAST") == "ACCEPT"
                for kind, destination in (
                    [("BROADCAST", "192.0.2.255"), ("MULTICAST", "239.7.0.1")]
                    if family == "ip4"
                    else [("MULTICAST", "ff02::114")]
                ):
                    assert (
                        verdict(
                            state,
                            family,
                            source=good,
                            destination=destination,
                            destination_type=kind,
                        )
                        == "DROP"
                    )

        run(start)
        verify()
        run(start)
        verify()
        run(stop)
        run(stop)
        verify(False)
        run(start)
        verify()
        run(rotated)
        verify(rotated=True)
        for family in ("ip4", "ip6"):
            run(start, family)
            verify(False)
            run(start)
            verify()
        assert all(
            len(state["PREROUTING"]) == (3 if family == "ip4" else 2)
            for family, state in json.loads(path.read_text()).items()
        )


if __name__ == "__main__":
    if sys.argv[1] == "mock":
        sys.exit(external(sys.argv[2], sys.argv[3], sys.argv[4:]))
    main(*sys.argv[1:])
