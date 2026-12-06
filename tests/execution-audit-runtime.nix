# Disposable kernel integration only. No host audit data or private inputs.
{ pkgs }:
let
  collector = pkgs.callPackage ../packages/execution-audit { };
  pressure = "${pkgs.python3}/bin/python3 -B ${./execution_audit_pressure.py}";
  marker =
    name:
    pkgs.runCommand name { nativeBuildInputs = [ pkgs.stdenv.cc ]; } ''
      $CC -x c ${pkgs.writeText "marker.c" "int main(void) { return 0; }"} -o "$out"
    '';
  recovered = marker "execution-audit-recovery-marker";
  recoveredKernel = marker "execution-audit-kernel-recovery-marker";
  recoveredBacklog = marker "execution-audit-backlog-recovery-marker";
  probe = pkgs.writeText "execution-audit-probe.py" ''
    import os
    fd = os.open("${pkgs.coreutils}/bin/true", os.O_RDONLY)
    os.execve(fd, ["true", "SYNTHETIC_ARGUMENT_MUST_NOT_SURVIVE"], {})
  '';
in
pkgs.testers.runNixOSTest {
  name = "execution-audit-runtime";
  nodes.machine = {
    imports = [ ../modules/security/execution-audit.nix ];
    system.stateVersion = "26.11";
    environment.etc."execution-audit-fixture".text = "public-synthetic-fixture\n";
    sys.security.executionAudit = {
      enable = true;
      scope = "all";
      rawArgumentsAccepted = true; # Synthetic disposable guest only.
    };
    users = {
      groups.execution-fixture = { };
      users.execution-fixture = {
        isSystemUser = true;
        uid = 994;
        group = "execution-fixture";
      };
    };
    systemd.services.execution-fixture = {
      serviceConfig = {
        Type = "oneshot";
        User = "execution-fixture";
        ExecStart = "${pkgs.python3}/bin/python3 -B ${probe}";
      };
    };
  };
  testScript = ''
    import json
    import shlex

    status_command = "${collector}/bin/execution-audit status --auditctl ${pkgs.lib.getExe' pkgs.audit "auditctl"} --state "

    def read_status(path: str = "/run/audit/auditd.state") -> dict:
        return json.loads(machine.succeed(status_command + path))

    def request_status() -> dict:
        machine.succeed("auditctl --signal state")
        machine.wait_until_succeeds("test -s /run/audit/auditd.state", timeout=30)
        return read_status()

    start_all()
    machine.wait_for_unit("auditd.service")
    machine.wait_until_succeeds("auditctl -l | grep -q nixconfig_exec")

    with subtest("real dispatcher attribution, service identity and execveat"):
        machine.succeed("systemctl start execution-fixture.service")
        select = "journalctl --quiet --no-pager -o cat _SYSTEMD_UNIT=auditd.service SYSLOG_IDENTIFIER=execution-audit"
        # Service completion does not drain auditd and journald. Wait for both
        # executions from this UID before taking the assertion snapshot.
        delivered = (
            "import json, sys; "
            "events = (json.loads(line) for line in sys.stdin); "
            "seen = {e.get('syscall') for e in events "
            "if e.get('event') == 'execution' and e.get('uid') == 994}; "
            "sys.exit(0 if {59, 322}.issubset(seen) else 1)"
        )
        machine.wait_until_succeeds(
            select + " | ${pkgs.python3}/bin/python3 -c " + shlex.quote(delivered)
        )
        records = [json.loads(line) for line in machine.succeed(select).splitlines()]
        events = [record for record in records if record.get("event") == "execution" and record.get("uid") == 994]
        assert any(record["syscall"] == 322 for record in events), "x86-64 fexecve must reach execveat"
        assert any(record["syscall"] == 59 for record in events), "service launch must reach execve"
        assert all(record["auid"] == 4294967295 for record in events)
        assert "SYNTHETIC_ARGUMENT_MUST_NOT_SURVIVE" not in json.dumps(records)

    with subtest("real numeric kernel and dispatcher report"):
        machine.succeed("auditctl --signal state")
        machine.wait_until_succeeds("test -s /run/audit/auditd.state")
        # Oneshot completion does not synchronize journal delivery. Exclude
        # earlier timer samples and assert on the sample that passes the wait.
        cursor = json.loads(machine.succeed("journalctl --quiet --no-pager -n 1 -o json"))["__CURSOR"]
        machine.succeed("systemctl start execution-audit-status.service")
        select = (
            "journalctl --quiet --no-pager -o cat --after-cursor=" + shlex.quote(cursor)
            + " _SYSTEMD_UNIT=execution-audit-status.service SYSLOG_IDENTIFIER=execution-audit-status"
        )
        delivered_status = (
            "import json, sys; "
            "records = [json.loads(line) for line in sys.stdin]; "
            "status = [r for r in records if isinstance(r, dict) "
            "and r.get('event') == 'execution_audit_status']; "
            "sys.exit(1) if not status else print(json.dumps(status[-1]))"
        )
        status = json.loads(machine.wait_until_succeeds(
            select + " | ${pkgs.python3}/bin/python3 -c " + shlex.quote(delivered_status), timeout=30
        ))
        assert status["status_complete"] == 1
        assert status["kernel_enabled"] == 1 and status["auditd_pid"] > 0
        assert status["kernel_lost"] == 0
        assert status["active_plugins"] >= 1 and status["dispatcher_overflow"] == 0
        assert status["dispatcher_limit"] == 8192
        assert 0 < status["dispatcher_peak"] <= status["dispatcher_limit"]

    with subtest("blocked plugin exposes overflow and resumes actual delivery"):
        # Keep auditd running: only its disposable plugin descendants stop.
        machine.succeed("systemctl stop execution-audit-status.timer")
        try:
            machine.succeed("${pressure} stop $(systemctl show auditd.service --property=MainPID --value)")
            # Stop as soon as overflow is observed. Small bounded chunks avoid
            # spending a long time in auditd's full-queue retry path.
            for attempt in range(12):
                machine.succeed("timeout 30 ${pressure} flood ${pkgs.coreutils}/bin/true 250")
                pressure_status = request_status()
                if pressure_status.get("status_complete") == 1 and pressure_status.get("dispatcher_overflow") == 1:
                    break
            assert pressure_status["status_complete"] == 1
            assert pressure_status["dispatcher_overflow"] == 1
            assert pressure_status["kernel_lost"] >= 0
            assert pressure_status["active_plugins"] >= 1
            assert 0 < pressure_status["dispatcher_peak"] <= pressure_status["dispatcher_limit"]
        finally:
            machine.succeed("${pressure} resume")
        for attempt in range(30):
            drained = request_status()
            if drained.get("status_complete") == 1 and drained.get("dispatcher_depth", 8192) < 128 and drained.get("kernel_backlog", 8192) < 128:
                break
            machine.sleep(1)
        assert drained["status_complete"] == 1
        assert drained["dispatcher_depth"] < 128 and drained["kernel_backlog"] < 128, drained
        machine.succeed("runuser -u execution-fixture -- ${recovered}")
        select = "journalctl --quiet --no-pager -o cat _SYSTEMD_UNIT=auditd.service SYSLOG_IDENTIFIER=execution-audit"
        machine.wait_until_succeeds(select + " | grep -Fq execution-audit-recovery-marker", timeout=120)
        # Sticky overflow evidence must not silently become an invented zero.
        assert request_status()["dispatcher_overflow"] == 1

    with subtest("controlled kernel rate loss is visible and forwarding recovers"):
        before = read_status()
        previous_rate = before["kernel_rate_limit"]
        try:
            machine.succeed("auditctl -r 1")
            machine.succeed("timeout 30 ${pressure} flood ${pkgs.coreutils}/bin/true 50")
            limited = read_status()
            assert limited["kernel_rate_limit"] == 1
            assert limited["kernel_lost"] > before["kernel_lost"]
        finally:
            machine.succeed("auditctl -r " + str(previous_rate))
        machine.succeed("runuser -u execution-fixture -- ${recoveredKernel}")
        machine.wait_until_succeeds(select + " | grep -Fq execution-audit-kernel-recovery-marker", timeout=120)
        after = read_status()
        assert after["kernel_rate_limit"] == previous_rate
        assert after["kernel_lost"] >= limited["kernel_lost"]

    with subtest("bounded kernel backlog pressure preserves loss evidence"):
        before = read_status()
        assert before["kernel_rate_limit"] == 0
        kernel_lines = machine.succeed("auditctl -s").splitlines()
        previous_wait = int(next(line.split()[1] for line in kernel_lines if line.startswith("backlog_wait_time ")))
        try:
            # Zero waiting keeps control commands usable while the disposable
            # daemon is stopped; both original settings are restored below.
            machine.succeed("auditctl --backlog_wait_time 0")
            machine.succeed("auditctl -b 64")
            machine.succeed("${pressure} stop-daemon $(systemctl show auditd.service --property=MainPID --value)")
            for attempt in range(8):
                machine.succeed("timeout 30 ${pressure} flood ${pkgs.coreutils}/bin/true 1000")
                backlog = read_status()
                if backlog["kernel_lost"] > before["kernel_lost"]:
                    break
            assert backlog["kernel_backlog_limit"] == 64
            assert backlog["kernel_lost"] > before["kernel_lost"], backlog
        finally:
            try:
                machine.succeed("${pressure} resume")
            finally:
                try:
                    machine.succeed("auditctl -b " + str(before["kernel_backlog_limit"]))
                finally:
                    machine.succeed("auditctl --backlog_wait_time " + str(previous_wait))
        for attempt in range(30):
            drained = request_status()
            if drained.get("status_complete") == 1 and drained.get("dispatcher_depth", 8192) < 128 and drained.get("kernel_backlog", 8192) < 128:
                break
            machine.sleep(1)
        assert drained["status_complete"] == 1
        assert drained["dispatcher_depth"] < 128 and drained["kernel_backlog"] < 128, drained
        assert drained["kernel_backlog_limit"] == before["kernel_backlog_limit"]
        assert drained["kernel_lost"] >= backlog["kernel_lost"]
        machine.succeed("runuser -u execution-fixture -- ${recoveredBacklog}")
        machine.wait_until_succeeds(select + " | grep -Fq execution-audit-backlog-recovery-marker", timeout=120)

    with subtest("native kernel status stays incomplete for unusable dispatcher state"):
        path = "/run/execution-audit-fixture-incomplete.state"
        machine.succeed("printf '%s' 'unsupported synthetic dispatcher state' > " + path)
        incomplete = read_status(path)
        assert incomplete["kernel_enabled"] == 1
        assert incomplete["status_complete"] == 0 and incomplete["state_fresh"] == 1
        assert "dispatcher_overflow" not in incomplete
        machine.succeed("cp /run/audit/auditd.state " + path)
        machine.succeed("touch -d @1 " + path)
        stale = read_status(path)
        assert stale["status_complete"] == 0 and stale["state_fresh"] == 0
        assert "dispatcher_overflow" not in stale
        machine.succeed("rm " + path)
        missing = read_status(path)
        assert missing["status_complete"] == 0 and missing["state_fresh"] == 0
        assert missing["kernel_enabled"] == 1
        assert "dispatcher_overflow" not in missing
  '';
}
