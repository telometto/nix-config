"""Process fault injection for the explicitly marked disposable audit VM only."""

import json
import os
import signal
import sys
from pathlib import Path

MARKER = Path("/etc/execution-audit-fixture")
SAVED = Path("/run/execution-audit-fixture-stopped.json")


def start_time(pid):
    # /proc stat's comm field can contain spaces and parentheses.
    return Path(f"/proc/{pid}/stat").read_text().rsplit(")", 1)[1].split()[19]


def descendants(pid):
    pending = [pid]
    found = set()
    while pending:
        parent = pending.pop()
        try:
            tasks = list(Path(f"/proc/{parent}/task").iterdir())
        except FileNotFoundError:
            continue
        for task in tasks:
            try:
                children = (task / "children").read_text().split()
            except FileNotFoundError:
                continue
            for child in map(int, children):
                if child != pid and child not in found:
                    found.add(child)
                    pending.append(child)
    return sorted(found)


def resume():
    if not SAVED.exists():
        return
    saved = json.loads(SAVED.read_text())
    for pid, started in saved.items():
        try:
            if start_time(pid) == started:
                os.kill(int(pid), signal.SIGCONT)
        except ProcessLookupError:
            pass
        except FileNotFoundError:
            pass
    SAVED.unlink()


def main():
    if MARKER.read_text() != "public-synthetic-fixture\n":
        raise RuntimeError("requires the marked disposable fixture")
    match sys.argv[1]:
        case "stop" | "stop-daemon":
            pid = int(sys.argv[2])
            if pid <= 1:
                raise ValueError("invalid fixture audit daemon")
            if Path(f"/proc/{pid}/comm").read_text().strip() != "auditd":
                raise RuntimeError("not the fixture audit daemon")
            targets = [pid] if sys.argv[1] == "stop-daemon" else descendants(pid)
            saved = {str(child): start_time(child) for child in targets}
            if not saved:
                raise RuntimeError("fixture plugin descendants not found")
            with SAVED.open("x") as output:
                json.dump(saved, output)
            try:
                for child in reversed(saved):
                    os.kill(int(child), signal.SIGSTOP)
            except BaseException:
                resume()
                raise
        case "resume":
            resume()
        case "flood":
            count = int(sys.argv[3])
            if not 1 <= count <= 2000:
                raise ValueError("fixture pressure count exceeds the bound")
            for _ in range(count):
                pid = os.posix_spawn(sys.argv[2], ["true"], {})
                _, status = os.waitpid(pid, 0)
                if status != 0:
                    raise RuntimeError("synthetic execution failed")
        case _:
            raise ValueError("unknown fixture action")


if __name__ == "__main__":
    main()
