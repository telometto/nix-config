{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.sys.security.executionAudit;
  collector = pkgs.callPackage ../../packages/execution-audit { };
  dispatcher = pkgs.writeShellScript "execution-audit-dispatcher" ''
    set -euo pipefail
    ${collector}/bin/execution-audit filter --key ${lib.escapeShellArg cfg.key} |
      ${pkgs.systemd}/bin/systemd-cat --identifier=execution-audit
  '';
  arches = [ "b64" ] ++ lib.optional pkgs.stdenv.hostPlatform.isx86_64 "b32";
  scopes =
    if cfg.scope == "all" then
      [ "" ]
    else
      [
        "-F auid>=1000 -F auid!=unset"
        "-F auid=0"
      ];
in
{
  options.sys.security.executionAudit = {
    enable = lib.mkEnableOption "execution metadata audit collection (raw audit records contain arguments)";
    scope = lib.mkOption {
      type = lib.types.enum [
        "unselected"
        "all"
        "interactive"
      ];
      default = "unselected";
      description = "Explicit coverage choice: all includes system services; interactive includes login UIDs >=1000 and root logins.";
    };
    rawArgumentsAccepted = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Acknowledge kernel audit EXECVE/PROCTITLE arguments in local audit/journal storage; approve retention before enabling.";
    };
    dispatcherQueueDepth = lib.mkOption {
      type = lib.types.ints.positive;
      default = 8192;
      description = "Provisional bounded auditd dispatcher queue; size from measured peak use and loss under the selected scope.";
    };
    key = lib.mkOption {
      type = lib.types.strMatching "[A-Za-z0-9_]{1,31}";
      default = "nixconfig_exec";
      description = "Audit key reserved exclusively for these exec rules.";
    };
  };
  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.scope != "unselected" && cfg.rawArgumentsAccepted;
        message = "executionAudit requires an explicit scope and accepted raw-argument privacy/retention policy";
      }
      {
        assertion = lib.versionAtLeast config.security.auditd.package.version "4.0.5";
        message = "executionAudit requires audit >=4.0.5 for periodic dispatcher status reports";
      }
    ];
    security = {
      audit = {
        enable = lib.mkDefault true;
        backlogLimit = lib.mkDefault 8192;
        failureMode = lib.mkDefault "printk";
        rules = lib.concatMap (
          arch: map (scope: "-a always,exit -F arch=${arch} -S execve,execveat ${scope} -k ${cfg.key}") scopes
        ) arches;
      };
      auditd = {
        enable = true;
        settings = {
          # Bounded local raw history; privacy and sizing still require an
          # operator decision. Do not copy raw audit records into the archive.
          max_log_file = lib.mkDefault 32;
          num_logs = lib.mkDefault 5;
          max_log_file_action = lib.mkDefault "ROTATE";
          overflow_action = lib.mkDefault "SYSLOG";
          q_depth = lib.mkDefault cfg.dispatcherQueueDepth;
          report_interval = 60;
        };
        plugins.execution-metadata = {
          active = true;
          path = dispatcher;
          format = "string";
        };
      };
    };
    systemd.services.execution-audit-status = {
      description = "Report numeric kernel and audit dispatcher health only";
      after = [ "auditd.service" ];
      requires = [ "auditd.service" ];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${collector}/bin/execution-audit status --auditctl ${lib.getExe' config.security.audit.package "auditctl"} --state /run/audit/auditd.state";
        SyslogIdentifier = "execution-audit-status";
        NoNewPrivileges = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        PrivateDevices = true;
        CapabilityBoundingSet = [ "CAP_AUDIT_CONTROL" ];
        RestrictAddressFamilies = [
          "AF_UNIX"
          "AF_NETLINK"
        ];
        TimeoutStartSec = "15s";
      };
    };
    systemd.timers.execution-audit-status = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "2m";
        OnUnitActiveSec = "1m";
      };
    };
  };
}
