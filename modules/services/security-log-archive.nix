{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.sys.services.securityLogArchive;
  package = pkgs.callPackage ../../packages/security-log-archive { };
  reader = "security-log-reader";
  uploader = "security-log-uploader";
  group = "security-log-archive";
  metricsDir = "/var/lib/prometheus-node-exporter/security-log-archive";
  searchAuthDir = "/var/lib/service-access-logs-auth";
  initializeSearch = pkgs.writeShellScript "initialize-service-access-logs-auth" ''
    ${pkgs.python3}/bin/python3 -B ${../../packages/security-log-archive/search_auth.py} \
      --directory ${searchAuthDir} --backend-port ${toString cfg.localSearch.backendPort} --openssl ${pkgs.openssl}/bin/openssl
    chown root:service-access-logs-readers ${searchAuthDir}/reader-password
    chown root:${group} ${searchAuthDir}/writer-password
    chmod 0440 ${searchAuthDir}/reader-password ${searchAuthDir}/writer-password
  '';
  secretPath = name: "/run/secrets/security-log-archive/${name}";
  sshArgs =
    identity:
    [
      "-F"
      "/dev/null"
      "-T"
      "-o"
      "BatchMode=yes"
      "-o"
      "IdentitiesOnly=yes"
      "-o"
      "StrictHostKeyChecking=yes"
      "-o"
      "ConnectTimeout=10"
      "-o"
      "ServerAliveInterval=10"
      "-o"
      "ServerAliveCountMax=2"
      "-o"
      "UserKnownHostsFile=${cfg.knownHostsFile}"
      "-p"
      (toString cfg.sshPort)
    ]
    ++ lib.optionals (identity != null) [
      "-i"
      identity
    ];
  transport = pkgs.writeShellScript "security-log-archive-transport" ''
    exec ${pkgs.openssh}/bin/ssh ${lib.escapeShellArgs (sshArgs null)} \
      -i "$CREDENTIALS_DIRECTORY/upload-ssh" ${lib.escapeShellArg cfg.sshTarget} \
      ${lib.escapeShellArg "rclone serve restic --stdio --append-only ${cfg.repositoryName}"}
  '';
  base = {
    host = cfg.sourceHost;
    repository_id = cfg.repositoryId;
    repository = "rclone:${cfg.repositoryName}";
    admin_repository = "sftp:${cfg.sshTarget}:./${cfg.repositoryName}";
    state_dir = cfg.stateDir;
    staging_dir = cfg.stagingDir;
    buffer_bytes = cfg.bufferBytes;
    min_free_bytes = cfg.minFreeBytes;
    seal_seconds = 30;
    retention_days = cfg.retentionDays;
    critical_retention_days = cfg.criticalRetentionDays;
    host_audit_enabled = config.sys.security.hostAccessAudit.enable or false;
    metrics_file = "${metricsDir}/archive.prom";
    upload_options = {
      "rclone.program" = toString transport;
      "rclone.args" = "serve restic --stdio --append-only";
    };
    provenance = {
      configuration_revision = config.system.configurationRevision;
      nixos_version = config.system.nixos.version;
      restic_version = pkgs.restic.version;
      lock_sha256 = builtins.hashFile "sha256" ../../flake.lock;
    };
  }
  // lib.optionalAttrs cfg.localSearch.enable {
    local_search = {
      port = cfg.localSearch.port;
      host_security = cfg.localSearch.hostSecurity;
      tls_ca_file = "${searchAuthDir}/certificate.pem";
      read_auth = {
        username = "reader";
        password_file = "${searchAuthDir}/reader-password";
      };
      write_auth = {
        username = "writer";
        password_file = "${searchAuthDir}/writer-password";
      };
    };
  };
  uploadConfig = pkgs.writeText "security-log-archive.json" (builtins.toJSON base);
  adminConfig = pkgs.writeText "security-log-archive-admin.json" (
    builtins.toJSON (
      base
      // {
        host = cfg.admin.sourceHost;
        repository_id = cfg.admin.repositoryId;
        admin_repository = "sftp:${cfg.admin.sshTarget}:./${cfg.admin.repositoryName}";
        retention_days = cfg.admin.retentionDays;
        critical_retention_days = cfg.admin.criticalRetentionDays;
        staging_dir = cfg.admin.cacheDir;
        credentials = {
          password = cfg.admin.passwordFile;
        };
        admin_options."sftp.command" = lib.escapeShellArgs (
          [ "${pkgs.openssh}/bin/ssh" ]
          ++ sshArgs cfg.admin.identityFile
          ++ [
            "-s"
            cfg.admin.sshTarget
            "sftp"
          ]
        );
      }
    )
  );
  hardening = {
    NoNewPrivileges = true;
    ProtectSystem = "strict";
    ProtectHome = true;
    PrivateTmp = true;
    PrivateDevices = true;
    ProtectKernelTunables = true;
    ProtectKernelModules = true;
    ProtectControlGroups = true;
    RestrictSUIDSGID = true;
    RestrictNamespaces = true;
    LockPersonality = true;
    UMask = "0007";
    MemoryMax = "256M";
    TasksMax = 64;
    CapabilityBoundingSet = "";
  };
  absolute = value: lib.hasPrefix "/" value && !(lib.hasInfix "/../" value);
in
{
  options.sys.services.securityLogArchive = {
    enable = lib.mkEnableOption "durable off-host security-log archival";
    sourceHost = lib.mkOption {
      type = lib.types.str;
      default = "blizzard";
      description = "Host whose selected journals are archived";
    };
    sshTarget = lib.mkOption {
      type = lib.types.strMatching "[A-Za-z0-9._-]+@[A-Za-z0-9.-]+";
      default = "zh6100@zh6100.rsync.net";
      description = "Pinned rsync.net account and server";
    };
    sshPort = lib.mkOption {
      type = lib.types.port;
      default = 22;
    };
    repositoryName = lib.mkOption {
      type = lib.types.strMatching "[A-Za-z0-9_-]+";
      default = "blizzard-security-logs";
      description = "Dedicated repository, relative to the rsync.net account";
    };
    repositoryId = lib.mkOption {
      type = lib.types.nullOr (lib.types.strMatching "[0-9a-f]{64}");
      default = null;
      description = "Repository ID recorded during independent provisioning";
    };
    knownHostsFile = lib.mkOption {
      type = lib.types.str;
      default = "/etc/ssh/security-log-archive-known-hosts";
      description = "Independently verified SSH host-key file";
    };
    stateDir = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/security-log-archive";
    };
    stagingDir = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/security-log-archive-upload";
    };
    bufferBytes = lib.mkOption {
      type = lib.types.ints.positive;
      default = 20 * 1024 * 1024 * 1024;
      description = "Spool budget including a reservation for upload staging and metadata";
    };
    minFreeBytes = lib.mkOption {
      type = lib.types.ints.unsigned;
      default = 5 * 1024 * 1024 * 1024;
      description = "Filesystem free-space floor; collection pauses before crossing it";
    };
    retentionDays = lib.mkOption {
      type = lib.types.ints.positive;
      default = 365;
      description = "Detailed local search and independent archive retention; never thin snapshots";
    };
    criticalRetentionDays = lib.mkOption {
      type = lib.types.ints.positive;
      default = cfg.retentionDays;
      description = "Independent retention for critical host snapshots; at least retentionDays. Local search still uses retentionDays.";
    };
    localSearch = {
      enable = lib.mkEnableOption "independently acknowledged local request history";
      hostSecurity = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Also index allowlisted host authentication, file-audit and lifecycle evidence in the shared search database.";
      };
      port = lib.mkOption {
        type = lib.types.port;
        default = 9429;
        description = "Loopback-only authenticated access-history gateway port";
      };
      backendPort = lib.mkOption {
        type = lib.types.port;
        default = cfg.localSearch.port + 1;
        description = "Separate loopback VictoriaLogs backend; independently authenticated against direct access.";
      };
      maxDiskBytes = lib.mkOption {
        type = lib.types.nullOr lib.types.ints.positive;
        default = null;
        description = "Explicit measured disk budget; required before enabling local search";
      };
    };
    identityFile = lib.mkOption {
      type = lib.types.str;
      default = secretPath "upload-ssh";
    };
    passwordFile = lib.mkOption {
      type = lib.types.str;
      default = secretPath "password";
    };
    heartbeatUrlFile = lib.mkOption {
      type = lib.types.str;
      default = secretPath "heartbeat-url";
    };
    admin = {
      enable = lib.mkEnableOption "manual security-log archive recovery and retention commands";
      sshTarget = lib.mkOption {
        type = lib.types.str;
        default = cfg.sshTarget;
        description = "Remote administration account; simultaneous collection requires a distinct independently confined account.";
      };
      cacheDir = lib.mkOption {
        type = lib.types.str;
        default = "/var/cache/security-log-archive-admin";
        description = "Private administrative cache, separate from the uploading service's writable staging directory.";
      };
      sourceHost = lib.mkOption {
        type = lib.types.str;
        default = cfg.sourceHost;
        description = "Independently administered source; must differ from this host when also collecting.";
      };
      repositoryName = lib.mkOption {
        type = lib.types.strMatching "[A-Za-z0-9_-]+";
        default = cfg.repositoryName;
      };
      repositoryId = lib.mkOption {
        type = lib.types.nullOr (lib.types.strMatching "[0-9a-f]{64}");
        default = cfg.repositoryId;
      };
      retentionDays = lib.mkOption {
        type = lib.types.ints.positive;
        default = cfg.retentionDays;
      };
      criticalRetentionDays = lib.mkOption {
        type = lib.types.ints.positive;
        default = cfg.criticalRetentionDays;
      };
      identityFile = lib.mkOption {
        type = lib.types.str;
        default = secretPath "admin-ssh";
      };
      passwordFile = lib.mkOption {
        type = lib.types.str;
        default = secretPath "password";
      };
    };
    package = lib.mkOption {
      type = lib.types.package;
      default = package;
      readOnly = true;
      description = "Archive CLI built from this repository";
    };
    clientConfigFile = lib.mkOption {
      type = lib.types.path;
      default = uploadConfig;
      readOnly = true;
      description = "Public uploader configuration; credentials are loaded at runtime";
    };
  };

  config = lib.mkMerge [
    (lib.mkIf cfg.localSearch.enable {
      users.groups.service-access-logs-readers.members =
        lib.optional config.services.grafana.enable "grafana"
        ++ lib.optional config.services.prometheus.enable "prometheus";
      assertions = [
        {
          assertion = cfg.localSearch.port != cfg.localSearch.backendPort;
          message = "securityLogArchive search gateway and backend ports must differ";
        }
        {
          assertion = cfg.enable;
          message = "securityLogArchive.localSearch requires the shared archive collector";
        }
        {
          assertion = cfg.localSearch.maxDiskBytes != null;
          message = "securityLogArchive.localSearch needs an explicit measured maxDiskBytes budget";
        }
      ];
      systemd = {
        services = {
          service-access-logs-credentials = {
            description = "Initialize persistent private local search credentials";
            before = [
              "service-access-logs.service"
              "service-access-logs-auth.service"
            ];
            serviceConfig = hardening // {
              Type = "oneshot";
              RemainAfterExit = true;
              User = "root";
              StateDirectory = "service-access-logs-auth";
              StateDirectoryMode = "0751";
              ExecStart = initializeSearch;
              CapabilityBoundingSet = [
                "CAP_CHOWN"
                "CAP_FOWNER"
                "CAP_DAC_OVERRIDE"
              ];
              PrivateNetwork = true;
            };
          };
          service-access-logs-auth = {
            description = "Authenticate and authorize local search clients";
            wantedBy = [ "multi-user.target" ];
            requires = [
              "service-access-logs-credentials.service"
              "service-access-logs.service"
            ];
            after = [
              "service-access-logs-credentials.service"
              "service-access-logs.service"
            ];
            restartTriggers = [ initializeSearch ];
            serviceConfig = hardening // {
              DynamicUser = true;
              LoadCredential = [
                "policy:${searchAuthDir}/proxy.json"
                "certificate:${searchAuthDir}/certificate.pem"
                "key:${searchAuthDir}/key.pem"
                "admin-password:${searchAuthDir}/admin-password"
              ];
              ExecStart = "${pkgs.victoriametrics}/bin/vmauth -httpListenAddr=127.0.0.1:${toString cfg.localSearch.port} -auth.config=%d/policy -pprofAuthKey=file://%d/admin-password -flagsAuthKey=file://%d/admin-password -reloadAuthKey=file://%d/admin-password -metricsAuthKey=file://%d/admin-password -tls=true -tlsCertFile=%d/certificate -tlsKeyFile=%d/key -backend.TLSCAFile=%d/certificate";
              Restart = "on-failure";
              RestartSec = "5s";
              IPAddressDeny = "any";
              IPAddressAllow = "localhost";
              RestrictAddressFamilies = [
                "AF_INET"
                "AF_INET6"
                "AF_UNIX"
              ];
            };
          };
          service-access-logs = {
            description = "Local searchable service request history";
            wantedBy = [ "multi-user.target" ];
            requires = [ "service-access-logs-credentials.service" ];
            after = [ "service-access-logs-credentials.service" ];
            serviceConfig = hardening // {
              DynamicUser = true;
              LoadCredential = [
                "backend-password:${searchAuthDir}/backend-password"
                "certificate:${searchAuthDir}/certificate.pem"
                "key:${searchAuthDir}/key.pem"
              ];
              StateDirectory = "service-access-logs";
              StateDirectoryMode = "0700";
              ExecStart = lib.concatStringsSep " " [
                "${pkgs.victorialogs}/bin/victoria-logs"
                "-storageDataPath=/var/lib/service-access-logs"
                "-httpListenAddr=127.0.0.1:${toString cfg.localSearch.backendPort}"
                "-httpAuth.username=backend"
                "-httpAuth.password=file://%d/backend-password"
                "-tls=true"
                "-tlsCertFile=%d/certificate"
                "-tlsKeyFile=%d/key"
                "-retentionPeriod=${toString cfg.retentionDays}d"
                "-retention.maxDiskSpaceUsageBytes=${toString cfg.localSearch.maxDiskBytes}"
                "-storage.minFreeDiskSpaceBytes=${toString cfg.minFreeBytes}"
                "-snapshotsMaxAge=600s"
              ];
              # Database resource use needs its own measured budget, separately
              # from the bounded 256 MiB segment consumers.
              MemoryMax = "1G";
              Restart = "on-failure";
              RestartSec = "5s";
              IPAddressDeny = "any";
              IPAddressAllow = "localhost";
              RestrictAddressFamilies = [
                "AF_INET"
                "AF_INET6"
                "AF_UNIX"
              ];
            };
          };
          security-log-archive-search = {
            description = "Deliver and verify sealed request records in local search";
            requires = [ "service-access-logs-auth.service" ];
            after = [
              "service-access-logs-auth.service"
              "service-access-logs.service"
              "security-log-archive-collector.service"
            ];
            serviceConfig = hardening // {
              Type = "oneshot";
              User = uploader;
              Group = group;
              ExecStart = "${package}/bin/security-log-archive --config ${uploadConfig} search";
              TimeoutStartSec = "60s";
              ReadWritePaths = [
                cfg.stateDir
                metricsDir
              ];
              IPAddressDeny = "any";
              IPAddressAllow = "localhost";
              RestrictAddressFamilies = [
                "AF_INET"
                "AF_UNIX"
              ];
            };
          };
        };
        timers.security-log-archive-search = {
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnBootSec = "1m";
            OnUnitActiveSec = "1m";
            AccuracySec = "1s";
          };
        };
        services.grafana = lib.mkIf config.services.grafana.enable {
          requires = [ "service-access-logs-credentials.service" ];
          after = [ "service-access-logs-credentials.service" ];
        };
        services.prometheus = lib.mkIf config.services.prometheus.enable {
          requires = [ "service-access-logs-credentials.service" ];
          after = [ "service-access-logs-credentials.service" ];
        };
      };
    })
    (lib.mkIf (cfg.enable || cfg.admin.enable) {
      assertions = [
        {
          assertion =
            (!cfg.enable || cfg.repositoryId != null) && (!cfg.admin.enable || cfg.admin.repositoryId != null);
          message = "securityLogArchive requires the independently provisioned repositoryId";
        }
        {
          assertion = lib.all absolute [
            cfg.stateDir
            cfg.stagingDir
            cfg.knownHostsFile
            cfg.identityFile
            cfg.passwordFile
            cfg.heartbeatUrlFile
            cfg.admin.identityFile
            cfg.admin.passwordFile
            cfg.admin.cacheDir
          ];
          message = "securityLogArchive state and credential paths must be absolute";
        }
        {
          assertion = cfg.stateDir != cfg.stagingDir;
          message = "securityLogArchive staging and spool directories must differ";
        }
        {
          assertion = cfg.bufferBytes >= 256 * 1024 * 1024;
          message = "securityLogArchive needs at least 256 MiB for bounded staging and metadata";
        }
        {
          assertion = cfg.admin.identityFile != cfg.identityFile;
          message = "securityLogArchive requires distinct upload and administration SSH credentials";
        }
        {
          assertion =
            !cfg.admin.enable
            || (
              cfg.admin.sourceHost != config.networking.hostName
              && (!cfg.enable || cfg.admin.repositoryId != cfg.repositoryId)
            );
          message = "securityLogArchive cannot administer this host's evidence or the same repository it uploads to";
        }
        {
          assertion = !cfg.enable || !cfg.admin.enable || cfg.sshTarget != cfg.admin.sshTarget;
          message = "securityLogArchive simultaneous collection and administration require separate remote accounts; distinct repository IDs do not constrain SFTP authority";
        }
        {
          assertion =
            cfg.criticalRetentionDays >= cfg.retentionDays
            && cfg.admin.criticalRetentionDays >= cfg.admin.retentionDays;
          message = "securityLogArchive critical retention cannot be shorter than ordinary retention";
        }
        {
          assertion =
            !cfg.enable
            || !cfg.admin.enable
            || (
              cfg.admin.passwordFile != cfg.passwordFile
              && cfg.admin.cacheDir != cfg.stagingDir
              && cfg.admin.cacheDir != "${cfg.stagingDir}/cache"
            );
          message = "securityLogArchive simultaneous roles need separate repository password files and administrative cache";
        }
      ];
    })
    (lib.mkIf cfg.enable {
      assertions = [
        {
          assertion = cfg.sourceHost == config.networking.hostName;
          message = "securityLogArchive sourceHost must match the collecting host";
        }
      ];
      users = {
        groups.${group} = { };
        users = {
          ${reader} = {
            isSystemUser = true;
            inherit group;
            extraGroups = [ "systemd-journal" ];
          };
          ${uploader} = {
            isSystemUser = true;
            inherit group;
          };
        };
      };
      services.journald.settings.Journal.Storage = "persistent";
      services.prometheus.exporters.node = {
        enabledCollectors = [ "textfile" ];
        extraFlags = [ "--collector.textfile.directory=${metricsDir}" ];
      };
      systemd = {
        tmpfiles.rules = [
          "d ${cfg.stateDir} 2770 ${reader} ${group} -"
          "d ${cfg.stateDir}/ready 2770 ${reader} ${group} -"
          "d ${cfg.stagingDir} 0700 ${uploader} ${group} -"
          "d ${metricsDir} 2775 ${reader} ${group} -"
        ];
        services = {
          security-log-archive-collector = {
            description = "Seal allowlisted security journal records into a durable spool";
            wantedBy = [ "multi-user.target" ];
            after = [
              "systemd-journal-flush.service"
              "systemd-tmpfiles-setup.service"
            ];
            serviceConfig = hardening // {
              User = reader;
              Group = group;
              SupplementaryGroups = [ "systemd-journal" ];
              ExecStart = "${package}/bin/security-log-archive --config ${uploadConfig} collect";
              Restart = "on-failure";
              RestartSec = "10s";
              TimeoutStopSec = "10s";
              PrivateNetwork = true;
              RestrictAddressFamilies = [ "AF_UNIX" ];
              ReadWritePaths = [
                cfg.stateDir
                metricsDir
              ];
            };
          };
          security-log-archive-upload = {
            description = "Commit sealed security records to append-only rsync.net storage";
            wants = [ "network-online.target" ];
            requires = [ "security-log-archive-collector.service" ];
            after = [
              "network-online.target"
              "security-log-archive-collector.service"
            ];
            serviceConfig = hardening // {
              Type = "oneshot";
              User = uploader;
              Group = group;
              ExecStart = "${package}/bin/security-log-archive --config ${uploadConfig} upload";
              TimeoutStartSec = "150s";
              ReadWritePaths = [
                cfg.stateDir
                cfg.stagingDir
                metricsDir
              ];
              RestrictAddressFamilies = [
                "AF_UNIX"
                "AF_INET"
                "AF_INET6"
              ];
              LoadCredential = [
                "upload-ssh:${cfg.identityFile}"
                "password:${cfg.passwordFile}"
                "heartbeat-url:${cfg.heartbeatUrlFile}"
              ];
            };
          };
        };
        timers.security-log-archive-upload = {
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnCalendar = "*-*-* *:0/2:00 UTC";
            Persistent = true;
            AccuracySec = "1s";
            RandomizedDelaySec = 0;
          };
        };
      };
    })
    (lib.mkIf cfg.admin.enable {
      environment.systemPackages = [
        (pkgs.writeShellScriptBin "security-log-archive-admin" ''
          exec ${package}/bin/security-log-archive --config ${adminConfig} "$@"
        '')
      ];
    })
  ];
}
