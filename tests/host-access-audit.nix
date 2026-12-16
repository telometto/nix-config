{ pkgs }:
let
  inherit (pkgs) lib;
  evaluate =
    settings:
    (import (pkgs.path + "/nixos/lib/eval-config.nix") {
      inherit pkgs;
      system = pkgs.stdenv.hostPlatform.system;
      modules = [
        ../modules/services/security-log-archive.nix
        ../modules/security/host-access-audit.nix
        {
          system.stateVersion = "26.11";
          networking.hostName = "source";
        }
        settings
      ];
    }).config;
  off = evaluate { };
  enabled = {
    sys.security.hostAccessAudit.enable = true;
    sys.services.securityLogArchive = {
      enable = true;
      sourceHost = "source";
      repositoryId = lib.concatStrings (lib.replicate 64 "a");
      criticalRetentionDays = 730;
      localSearch = {
        enable = true;
        maxDiskBytes = 1024 * 1024 * 1024;
      };
    };
  };
  on = evaluate enabled;
  unprovisioned = evaluate { sys.security.hostAccessAudit.enable = true; };
  sameHostAdmin = evaluate (
    lib.recursiveUpdate enabled { sys.services.securityLogArchive.admin.enable = true; }
  );
  independent = evaluate (
    lib.recursiveUpdate enabled {
      sys.services.securityLogArchive.admin = {
        enable = true;
        sourceHost = "other";
        repositoryName = "other-security-logs";
        repositoryId = lib.concatStrings (lib.replicate 64 "b");
        passwordFile = "/run/secrets/other-password";
        sshTarget = "admin@independent.example.test";
      };
    }
  );
  failed = config: lib.filter (a: !a.assertion) config.assertions;
  cases = {
    disabledByDefault =
      !off.security.auditd.enable && !(off.systemd.services ? host-access-audit-watches);
    noExecutionRules = on.security.audit.rules == [ ];
    nativePlugin = on.security.auditd.plugins.host-access-metadata.active;
    boundedRawRotation =
      on.security.auditd.settings.max_log_file == 32 && on.security.auditd.settings.num_logs == 5;
    boundedJournal = on.services.journald.settings.Journal.SystemMaxUse == "2G";
    periodicWatches = on.systemd.timers.host-access-audit-watches.timerConfig.OnUnitActiveSec == "1m";
    durableSearch = on.sys.services.securityLogArchive.localSearch.hostSecurity;
    independentRetention =
      on.sys.services.securityLogArchive.criticalRetentionDays == 730
      && on.sys.services.securityLogArchive.retentionDays == 365;
    requiresCustody = lib.any (
      a: lib.hasPrefix "hostAccessAudit requires the independently" a.message
    ) (failed unprovisioned);
    forbidsOwnArchiveAdministration = lib.any (
      a: lib.hasPrefix "securityLogArchive cannot administer" a.message
    ) (failed sameHostAdmin);
    allowsIndependentOtherHostAdministration =
      !(lib.any (a: lib.hasPrefix "securityLogArchive" a.message) (failed independent));
    rejectsSharedRemoteAuthority =
      lib.any
        (
          a:
          lib.hasPrefix "securityLogArchive simultaneous collection and administration require separate remote accounts" a.message
        )
        (
          failed (
            evaluate (
              lib.recursiveUpdate enabled {
                sys.services.securityLogArchive.admin = {
                  enable = true;
                  sourceHost = "other";
                  repositoryId = lib.concatStrings (lib.replicate 64 "b");
                  passwordFile = "/run/secrets/other-password";
                };
              }
            )
          )
        );
  };
  source = pkgs.linkFarm "host-access-audit-public-fixture" (
    map
      (name: {
        inherit name;
        path = ../. + "/${name}";
      })
      [
        "packages/host-access-audit/audit.py"
        "packages/security-log-archive/model.py"
        "packages/security-log-archive/archive.py"
        "packages/security-log-archive/access.py"
        "packages/security-log-archive/search_auth.py"
        "tests/host_access_audit_test.py"
        "tests/host_access_audit_runtime.py"
        "dashboards/shared/host-access-audit.json"
      ]
  );
in
assert lib.assertMsg (lib.all (v: v) (
  builtins.attrValues cases
)) "Host access audit module contracts failed";
pkgs.runCommand "host-access-audit-tests"
  {
    nativeBuildInputs = [
      pkgs.python3
      pkgs.restic
      pkgs.victorialogs
      pkgs.victoriametrics
      pkgs.openssl
      (pkgs.callPackage ../packages/host-access-audit { })
    ];
    passthru = { inherit cases; };
  }
  ''
    host-access-audit --help >/dev/null
    python3 -B ${source}/tests/host_access_audit_test.py
    python3 -B ${source}/tests/host_access_audit_runtime.py --victorialogs ${pkgs.victorialogs}/bin/victoria-logs --vmauth ${pkgs.victoriametrics}/bin/vmauth
    touch "$out"
  ''
