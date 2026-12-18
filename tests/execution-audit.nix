{ pkgs }:
let
  inherit (pkgs) lib;
  evaluate =
    settings:
    (import (pkgs.path + "/nixos/lib/eval-config.nix") {
      inherit pkgs;
      system = pkgs.stdenv.hostPlatform.system;
      modules = [
        ../modules/security/execution-audit.nix
        {
          system.stateVersion = "26.11";
          sys.security.executionAudit = settings;
        }
      ];
    }).config;
  off = evaluate { };
  enabled =
    scope:
    evaluate {
      enable = true;
      inherit scope;
      rawArgumentsAccepted = true;
    };
  all = enabled "all";
  interactive = enabled "interactive";
  unaccepted = evaluate { enable = true; };
  cases = {
    disabledByDefault = !off.security.auditd.enable && !(off.systemd.services ? execution-audit-status);
    operatorDecisionRequired = lib.any (
      a: !a.assertion && lib.hasPrefix "executionAudit requires an explicit" a.message
    ) unaccepted.assertions;
    allIncludesServiceAccounts = lib.all (rule: !(lib.hasInfix "auid" rule)) all.security.audit.rules;
    bothExecSyscalls = lib.all (rule: lib.hasInfix "-S execve,execveat" rule) all.security.audit.rules;
    bothArchitectures = lib.length all.security.audit.rules == 2;
    interactiveExplicitlyScoped =
      lib.length interactive.security.audit.rules == 4
      && lib.all (rule: lib.hasInfix "-F auid" rule) interactive.security.audit.rules;
    realNativePlugin =
      all.security.auditd.plugins.execution-metadata.active
      && all.security.auditd.plugins.execution-metadata.format == "string";
    noRawSyslogPlugin = !all.security.auditd.plugins.syslog.active;
    boundedRawRotation =
      all.security.auditd.settings.max_log_file == 32
      && all.security.auditd.settings.num_logs == 5
      && all.security.auditd.settings.max_log_file_action == "ROTATE";
    dispatcherStatus =
      all.security.auditd.settings.report_interval == 60
      && all.security.auditd.settings.q_depth == 8192
      && all.systemd.timers.execution-audit-status.timerConfig.OnUnitActiveSec == "1m";
  };
  source = pkgs.linkFarm "execution-audit-public-fixture" [
    {
      name = "packages/execution-audit/audit.py";
      path = ../packages/execution-audit/audit.py;
    }
    {
      name = "packages/security-log-archive/model.py";
      path = ../packages/security-log-archive/model.py;
    }
    {
      name = "tests/execution_audit_test.py";
      path = ./execution_audit_test.py;
    }
  ];
in
assert lib.assertMsg (lib.all (passed: passed) (
  lib.attrValues cases
)) "Execution audit module contracts failed";
pkgs.runCommand "execution-audit-tests"
  {
    nativeBuildInputs = with pkgs; [
      python3
      (callPackage ../packages/execution-audit { })
    ];
    passthru = { inherit cases; };
  }
  ''
    execution-audit --help >/dev/null
    python3 -B ${source}/tests/execution_audit_test.py
    touch "$out"
  ''
