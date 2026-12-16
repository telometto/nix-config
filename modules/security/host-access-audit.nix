{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.sys.security.hostAccessAudit;
  archive = config.sys.services.securityLogArchive;
  package = pkgs.callPackage ../../packages/host-access-audit { };
  health = pkgs.callPackage ../../packages/execution-audit { };
  auditctl = lib.getExe' config.security.audit.package "auditctl";
  dispatcher = pkgs.writeShellScript "host-access-audit-dispatcher" ''
    set -euo pipefail
    ${package}/bin/host-access-audit filter |
      ${pkgs.systemd}/bin/systemd-cat --identifier=host-access-audit
  '';
  watches = pkgs.writeText "host-access-audit-watches.json" (
    builtins.toJSON {
      arches = [ "b64" ] ++ lib.optional pkgs.stdenv.hostPlatform.isx86_64 "b32";
      watches = lib.concatLists (
        lib.mapAttrsToList (key: paths: map (path: { inherit key path; }) paths) cfg.watches
      );
    }
  );
  hardening = {
    Type = "oneshot";
    NoNewPrivileges = true;
    ProtectSystem = "strict";
    ProtectHome = "read-only";
    PrivateTmp = true;
    PrivateDevices = true;
    CapabilityBoundingSet = [
      "CAP_AUDIT_CONTROL"
      "CAP_DAC_READ_SEARCH"
    ];
    RestrictAddressFamilies = [
      "AF_UNIX"
      "AF_NETLINK"
    ];
    TimeoutStartSec = "45s";
  };
in
{
  options.sys.security.hostAccessAudit = {
    enable = lib.mkEnableOption "host login, privilege and targeted security-file metadata";
    watches = lib.mkOption {
      type = lib.types.attrsOf (lib.types.listOf (lib.types.strMatching "/[A-Za-z0-9_./@+-]+"));
      default = {
        nixcfg_accounting = [
          "/var/log/wtmp"
          "/var/log/btmp"
          "/var/log/lastlog"
        ];
        nixcfg_identity = [
          "/etc/passwd"
          "/etc/shadow"
          "/etc/group"
          "/etc/gshadow"
          "/etc/pam.d"
        ];
        nixcfg_keys = [
          "/etc/ssh"
        ]
        ++ map (user: "${user.home}/.ssh") (
          builtins.attrValues (
            lib.filterAttrs (name: user: user.isNormalUser || name == "root") config.users.users
          )
        );
        nixcfg_privilege = [
          "/etc/sudoers"
          "/etc/sudoers.d"
          "/etc/polkit-1"
        ];
        nixcfg_logging = [
          "/etc/audit"
          "/etc/systemd/journald.conf"
          "/etc/systemd/journald.conf.d"
          "/etc/nixos"
        ];
      };
      description = "Existing paths watched for writes/attributes, including service accounts. Missing paths remain explicit coverage gaps and are retried each minute; files are never created by the watcher.";
    };
    journalMaxUse = lib.mkOption {
      type = lib.types.str;
      default = "2G";
      description = "Provisional journal ceiling; measure coverage and capacity before activation.";
    };
  };
  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = archive.enable && archive.localSearch.enable;
        message = "hostAccessAudit requires the independently provisioned archive and measured local search budget";
      }
      {
        assertion = config.security.audit.enable != "lock";
        message = "hostAccessAudit needs mutable audit rules to retry absent or recreated watch paths";
      }
      {
        assertion = lib.versionAtLeast config.security.auditd.package.version "4.0.5";
        message = "hostAccessAudit requires audit >=4.0.5 for numeric dispatcher health";
      }
      {
        assertion = lib.all (
          key:
          builtins.elem key [
            "nixcfg_accounting"
            "nixcfg_identity"
            "nixcfg_keys"
            "nixcfg_privilege"
            "nixcfg_logging"
          ]
        ) (builtins.attrNames cfg.watches);
        message = "hostAccessAudit watch keys must use the reserved metadata categories";
      }
    ];
    sys.services.securityLogArchive.localSearch.hostSecurity = true;
    environment.etc."host-access-audit/coverage.json".text = builtins.toJSON {
      version = 1;
      host = config.networking.hostName;
      configurationOnly = true;
      collectorEnabled = archive.enable;
      localSearchEnabled = archive.localSearch.enable;
      inherit (cfg) watches;
      sources = [
        "OpenSSH and dedicated scanner listener"
        "native audit PAM/session/account/privilege events"
        "tailscaled SSH connection/session reports"
        "targeted file writes and attributes"
        "selected kernel and PID1 lifecycle"
      ];
      gaps = [
        "Missing watch paths are retried once per minute; inspect numeric watch reports"
        "NixOS symlink/generation replacement and accounting rotation require disposable acceptance"
        "Unknown Tailscale log formats retain connection metadata only; no complete session transcript"
        "Host-kernel rules do not observe guest kernels or application-internal actions"
        "File metadata cannot reconstruct overwritten accounting bytes"
        "Source compromise can forge or stop records before independent delivery"
      ];
    };
    security = {
      audit = {
        enable = lib.mkDefault true;
        backlogLimit = lib.mkDefault 8192;
        failureMode = lib.mkDefault "printk";
      };
      auditd = {
        enable = true;
        settings = {
          max_log_file = lib.mkDefault 32;
          num_logs = lib.mkDefault 5;
          max_log_file_action = lib.mkDefault "ROTATE";
          overflow_action = lib.mkDefault "SYSLOG";
          q_depth = lib.mkDefault 8192;
          report_interval = 60;
        };
        plugins.host-access-metadata = {
          active = true;
          path = dispatcher;
          format = "string";
        };
      };
    };
    services.journald.settings.Journal = {
      Storage = "persistent";
      SystemMaxUse = lib.mkDefault cfg.journalMaxUse;
      SystemKeepFree = lib.mkDefault "5G";
      MaxRetentionSec = lib.mkDefault "7day";
    };
    systemd = {
      services = {
        host-access-audit-watches = {
          description = "Install existing targeted audit watches and report missing coverage";
          wantedBy = [ "multi-user.target" ];
          after = [
            "auditd.service"
            "audit-rules-nixos.service"
          ];
          requires = [
            "auditd.service"
            "audit-rules-nixos.service"
          ];
          serviceConfig = hardening // {
            ExecStart = "${package}/bin/host-access-audit watches --config ${watches} --auditctl ${auditctl}";
            SyslogIdentifier = "host-access-audit-watches";
          };
        };
        host-access-audit-status = {
          description = "Report numeric host audit kernel and dispatcher health";
          after = [ "auditd.service" ];
          requires = [ "auditd.service" ];
          serviceConfig = hardening // {
            ExecStart = "${package}/bin/host-access-audit status --helper ${health}/bin/execution-audit --auditctl ${auditctl} --state /run/audit/auditd.state";
            SyslogIdentifier = "host-access-audit-status";
          };
        };
      };
      timers = lib.genAttrs [ "host-access-audit-watches" "host-access-audit-status" ] (_: {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = "1m";
          OnUnitActiveSec = "1m";
        };
      });
    };
  };
}
