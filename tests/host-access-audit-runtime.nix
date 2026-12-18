# Disposable host-kernel capture only. No private credentials or production logs.
{ pkgs }:
let
  collector = pkgs.callPackage ../packages/host-access-audit { };
in
pkgs.testers.runNixOSTest {
  name = "host-access-audit-runtime";
  nodes.machine = { lib, ... }: {
    imports = [
      ../modules/security/host-access-audit.nix
      ../modules/services/security-log-archive.nix
    ];
    system.stateVersion = "26.11";
    sys.security.hostAccessAudit = {
      enable = true;
      watches = lib.mkForce { nixcfg_keys = [ "/var/lib/host-audit-fixture" ]; };
    };
    sys.services.securityLogArchive = {
      enable = true;
      sourceHost = "machine";
      repositoryId = lib.concatStrings (lib.replicate 64 "a");
      criticalRetentionDays = 730;
      # The disposable VM disk cannot satisfy the production 5-GiB reserve.
      minFreeBytes = 0;
      bufferBytes = 256 * 1024 * 1024;
      localSearch = {
        enable = true;
        maxDiskBytes = 1024 * 1024 * 1024;
      };
    };
    # Real upload/recovery is covered by the public protocol fixture. This VM
    # exercises the kernel/dispatcher boundary with no external destination.
    systemd = {
      services.security-log-archive-upload.enable = lib.mkForce false;
      timers.security-log-archive-upload.enable = lib.mkForce false;
      tmpfiles.rules = [ "d /var/lib/host-audit-fixture 0777 root root -" ];
    };
    users.users.fixture = {
      isNormalUser = true;
      uid = 1000;
    };
    environment.systemPackages = with pkgs; [ python3 ];
  };
  testScript = ''
    import json
    import shlex

    start_all()
    machine.wait_for_unit("auditd.service")
    machine.wait_for_unit("security-log-archive-collector.service")
    machine.wait_for_unit("service-access-logs.service")
    machine.wait_for_unit("service-access-logs-auth.service")
    machine.fail("runuser -u fixture -- cat /var/lib/service-access-logs-auth/reader-password")
    reject_anonymous = "import urllib.request,urllib.error,ssl; c=ssl.create_default_context(cafile='/var/lib/service-access-logs-auth/certificate.pem'); r=urllib.request.Request('https://127.0.0.1:9429/select/logsql/query',data=b'query=*'); "
    reject_anonymous += "exec('try:\\n urllib.request.urlopen(r,context=c)\\nexcept urllib.error.HTTPError as e:\\n assert e.code == 401\\nelse:\\n raise AssertionError(\"anonymous search accepted\")')"
    machine.succeed("runuser -u fixture -- python3 -c " + shlex.quote(reject_anonymous))
    machine.wait_until_succeeds("auditctl -l | grep -q nixcfg_keys")
    select = "journalctl --quiet --no-pager -o cat _SYSTEMD_UNIT=auditd.service SYSLOG_IDENTIFIER=host-access-audit"
    machine.succeed("runuser -u fixture -- sh -c 'printf synthetic > /var/lib/host-audit-fixture/first; mv /var/lib/host-audit-fixture/first /var/lib/host-audit-fixture/rotated; printf recreated > /var/lib/host-audit-fixture/first'")
    visible = "import json,sys; records=[json.loads(line) for line in sys.stdin]; sys.exit(0 if any(r.get('event') == 'host_file_path' and r.get('path', str()).endswith('rotated') and r.get('uid') == 1000 for r in records) and any(r.get('event') == 'host_auth' for r in records) else 1)"
    machine.wait_until_succeeds(select + " | python3 -c " + shlex.quote(visible))
    records = [json.loads(line) for line in machine.succeed(select).splitlines()]
    paths = [r for r in records if r.get("event") == "host_file_path"]
    assert any(r.get("path", "").endswith("rotated") for r in paths)
    assert any(r.get("uid") == 1000 for r in paths)
    assert any(r.get("event") == "host_auth" for r in records), "native PAM session metadata must reach the dispatcher"
    assert not any(r.get("event") == "execution" for r in records)

    # Repeated watcher reconciliation must preserve unrelated rules and be
    # idempotent. No live accounting file is read or modified by this fixture.
    before = machine.succeed("auditctl -l")
    machine.succeed("systemctl start host-access-audit-watches.service")
    assert machine.succeed("auditctl -l") == before
    machine.succeed("auditctl --signal state")
    machine.wait_until_succeeds("test -s /run/audit/auditd.state")
    status = json.loads(machine.succeed("${collector}/bin/host-access-audit status --helper ${
      pkgs.callPackage ../packages/execution-audit { }
    }/bin/execution-audit --auditctl ${pkgs.audit}/bin/auditctl --state /run/audit/auditd.state"))
    assert status["status_complete"] == 1
    assert status["kernel_lost"] == 0 and status["dispatcher_overflow"] == 0
    assert status["active_plugins"] >= 1
    machine.wait_until_succeeds("test -n \"$(find /var/lib/security-log-archive/ready -name '*.jsonl' -print -quit)\"")
  '';
}
