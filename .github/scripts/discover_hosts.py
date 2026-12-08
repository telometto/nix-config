#!/usr/bin/env python3
"""Read the public physical-host inventory without evaluating private inputs."""

import argparse
import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
HOSTNAME = re.compile(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?")


def load_hosts(registry):
    hosts = json.loads(registry.read_text(encoding="utf-8"))
    if not isinstance(hosts, list) or not hosts:
        raise ValueError("physical-host inventory must be a nonempty JSON array")
    if any(not isinstance(host, str) or not HOSTNAME.fullmatch(host) for host in hosts):
        raise ValueError(
            "physical-host names must be lowercase DNS labels of 1–63 characters"
        )
    if len(hosts) != len(set(hosts)):
        raise ValueError("physical-host inventory must not contain duplicates")
    return hosts


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--registry", type=Path, default=ROOT / "lib/physical-hosts.json"
    )
    parser.add_argument("--format", choices=("json", "lines"), default="json")
    args = parser.parse_args()
    try:
        hosts = load_hosts(args.registry)
    except (OSError, ValueError) as error:
        parser.error(str(error))
    if args.format == "lines":
        print("\n".join(hosts))
    else:
        print(json.dumps(hosts, separators=(",", ":")))


if __name__ == "__main__":
    main()
