{ config, lib, ... }:
let
  cfg = config.sys.services.securityLogArchive;
  specifications = import ../../lib/security-log-archive-alerts.nix;
  rule = import ../../lib/security-log-archive-grafana.nix;
in
{
  sys.services.securityLogArchive = {
    enable = false;
    sourceHost = "snowfall";
    repositoryName = "snowfall-security-logs";
    repositoryId = null;
    passwordFile = "/run/secrets/security-log-archive/snowfall-password";
    criticalRetentionDays = 730;
    localSearch = {
      enable = false;
      maxDiskBytes = null;
      hostSecurity = true;
    };
    admin = {
      enable = false;
      sourceHost = "blizzard";
      repositoryName = "blizzard-security-logs";
      repositoryId = null;
      passwordFile = "/run/secrets/security-log-archive/password";
    };
  };
  sops.secrets = lib.mkMerge [
    (lib.mkIf cfg.admin.enable {
      "security-log-archive/admin-ssh" = {
        mode = "0400";
      };
      "security-log-archive/password" = {
        mode = "0400";
      };
    })
    (lib.mkIf cfg.enable {
      "security-log-archive/upload-ssh".mode = "0400";
      "security-log-archive/snowfall-password".mode = "0400";
      "security-log-archive/heartbeat-url".mode = "0400";
    })
  ];
  systemd.services.security-log-archive-upload = lib.mkIf cfg.enable {
    after = [ "sops-install-secrets.service" ];
    requires = [ "sops-install-secrets.service" ];
  };
  services.grafana.provision.alerting.rules.settings.groups = lib.mkIf cfg.enable [
    {
      orgId = 1;
      name = "security-log-archive";
      folder = "Security";
      interval = "1m";
      rules = map rule specifications;
    }
  ];
}
