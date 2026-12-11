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
        {
          system.stateVersion = "26.11";
          networking.hostName = "source";
          sys.services.securityLogArchive = settings;
        }
      ];
    }).config;
  enabled = {
    enable = true;
    sourceHost = "source";
    repositoryId = lib.concatStrings (lib.replicate 64 "a");
    localSearch = {
      enable = true;
      maxDiskBytes = 1024 * 1024 * 1024;
    };
  };
  off = evaluate { };
  on = evaluate enabled;
  longer = evaluate (enabled // { retentionDays = 730; });
  noBudget = evaluate (lib.recursiveUpdate enabled { localSearch.maxDiskBytes = null; });
  noArchive = evaluate { localSearch.enable = true; };
  cases = {
    disabledByDefault =
      !(off.systemd.services ? service-access-logs)
      && !(off.systemd.services ? security-log-archive-search);
    explicitBudgetRequired = lib.any (
      a: !a.assertion && lib.hasInfix "explicit measured maxDiskBytes" a.message
    ) noBudget.assertions;
    archiveRequired = lib.any (
      a: !a.assertion && lib.hasInfix "requires the shared archive collector" a.message
    ) noArchive.assertions;
    defaultYear = lib.hasInfix "-retentionPeriod=365d" on.systemd.services.service-access-logs.serviceConfig.ExecStart;
    configurableYear = lib.hasInfix "-retentionPeriod=730d" longer.systemd.services.service-access-logs.serviceConfig.ExecStart;
    loopbackOnly = lib.hasInfix "-httpListenAddr=127.0.0.1:9429" on.systemd.services.service-access-logs.serviceConfig.ExecStart;
    separateDatabase =
      on.systemd.services.service-access-logs.serviceConfig.StateDirectory == "service-access-logs";
    orphanCheckpointsExpire = lib.hasInfix "-snapshotsMaxAge=10m" on.systemd.services.service-access-logs.serviceConfig.ExecStart;
    independentConsumers =
      !(builtins.elem "security-log-archive-upload.service" (
        on.systemd.services.security-log-archive-search.after or [ ]
      ));
    noSearchCredentials =
      (on.systemd.services.security-log-archive-search.serviceConfig.LoadCredential or [ ]) == [ ];
    independentAdmin = on.sys.services.securityLogArchive.admin.enable == false;
  };
  failures = builtins.attrNames (lib.filterAttrs (_: ok: !ok) cases);
in
assert lib.assertMsg (
  failures == [ ]
) "Service access contracts failed: ${lib.concatStringsSep ", " failures}";
{
  inherit cases;
  serverCommand = on.systemd.services.service-access-logs.serviceConfig.ExecStart;
}
