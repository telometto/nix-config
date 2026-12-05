# Disposable kernel integration only. No host audit data or private inputs.
{ pkgs }:
let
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

    start_all()
    machine.wait_for_unit("auditd.service")
    machine.wait_until_succeeds("auditctl -l | grep -q nixconfig_exec")

    with subtest("real dispatcher attribution, service identity and execveat"):
        machine.succeed("systemctl start execution-fixture.service")
        select = "journalctl --quiet --no-pager -o cat _SYSTEMD_UNIT=auditd.service SYSLOG_IDENTIFIER=execution-audit"
        machine.wait_until_succeeds(select + " | grep -q '\"uid\":994'")
        records = [json.loads(line) for line in machine.succeed(select).splitlines()]
        events = [record for record in records if record.get("event") == "execution" and record.get("uid") == 994]
        assert any(record["syscall"] == 322 for record in events), "x86-64 fexecve must reach execveat"
        assert any(record["syscall"] == 59 for record in events), "service launch must reach execve"
        assert all(record["auid"] == 4294967295 for record in events)
        assert "SYNTHETIC_ARGUMENT_MUST_NOT_SURVIVE" not in json.dumps(records)

    with subtest("real numeric kernel and dispatcher report"):
        machine.succeed("auditctl --signal state")
        machine.wait_until_succeeds("test -s /run/audit/auditd.state")
        machine.succeed("systemctl start execution-audit-status.service")
        select = "journalctl --quiet --no-pager -o cat _SYSTEMD_UNIT=execution-audit-status.service SYSLOG_IDENTIFIER=execution-audit-status"
        status = json.loads(machine.succeed(select).splitlines()[-1])
        assert status["status_complete"] == 1
        assert status["kernel_enabled"] == 1 and status["auditd_pid"] > 0
        assert status["kernel_lost"] == 0
        assert status["active_plugins"] >= 1 and status["dispatcher_overflow"] == 0
        assert status["dispatcher_limit"] == 8192
        assert 0 < status["dispatcher_peak"] <= status["dispatcher_limit"]
  '';
}
