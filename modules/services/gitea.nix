{
  lib,
  config,
  pkgs,
  ...
}:
let
  cfg = config.sys.services.gitea;
  traefikLib = import ../../lib/traefik.nix { inherit lib; };

  useS3Creds =
    cfg.lfs.enable
    && cfg.lfs.s3Backend.enable
    && cfg.lfs.s3Backend.accessKeyFile != null
    && cfg.lfs.s3Backend.secretAccessKeyFile != null;

  useLfsJwt = cfg.lfs.enable && config.sys.secrets.giteaLfsJwtSecretFile != null;

  envFile = "/run/gitea/lfs-secrets.env";

  # Reads secrets directly from sops paths rather than using systemd LoadCredential,
  # which fails in MicroVM environments (cloud-hypervisor) with "Protocol error"
  preStartScript = pkgs.writeShellScript "gitea-lfs-secrets" ''
    set -euo pipefail
    : > "${envFile}"

    ${lib.optionalString useS3Creds ''
      echo "GITEA__LFS__MINIO_ACCESS_KEY_ID=$(cat "${cfg.lfs.s3Backend.accessKeyFile}")" >> "${envFile}"
      echo "GITEA__LFS__MINIO_SECRET_ACCESS_KEY=$(cat "${cfg.lfs.s3Backend.secretAccessKeyFile}")" >> "${envFile}"
    ''}

    ${lib.optionalString useLfsJwt ''
      echo "GITEA__SECURITY__LFS_JWT_SECRET=$(cat "${config.sys.secrets.giteaLfsJwtSecretFile}")" >> "${envFile}"
    ''}

    chmod 0400 "${envFile}"
  '';
in
{
  options.sys.services.gitea = {
    enable = lib.mkEnableOption "Gitea";

    port = lib.mkOption {
      type = lib.types.port;
      default = 3000;
      description = "HTTP port for Gitea web interface";
    };

    stateDir = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/gitea";
    };

    repositoryRoot = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Path to git repositories. Defaults to stateDir/repositories.";
    };

    openFirewall = lib.mkOption {
      type = lib.types.bool;
      default = false;
    };

    database = {
      type = lib.mkOption {
        type = lib.types.enum [
          "sqlite3"
          "mysql"
          "postgres"
        ];
        default = "postgres";
      };

      createDatabase = lib.mkOption {
        type = lib.types.bool;
        default = true;
      };
    };

    lfs = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
      };

      s3Backend = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Use S3-compatible backend (e.g., SeaweedFS) instead of local storage";
        };

        endpoint = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          example = "blizzard.mole-delta.ts.net:8333";
          description = ''
            S3 endpoint hostname:port (required if s3Backend.enable is true).
            Format: hostname:port (WITHOUT http:// prefix)
            Examples:
              - "127.0.0.1:8333" for local-only access
              - "blizzard.mole-delta.ts.net:8333" for Tailscale access
          '';
        };

        bucket = lib.mkOption {
          type = lib.types.str;
          default = "gitea";
          description = "S3 bucket name for LFS storage";
        };

        accessKeyFile = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "Path to a file containing the S3 access key";
        };

        secretAccessKeyFile = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "Path to a file containing the S3 secret access key";
        };

        useSSL = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Use HTTPS for S3 connection";
        };

        serveDirect = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = ''
            Enable SERVE_DIRECT to return signed S3 URLs for uploads/downloads.
            This allows clients to upload directly to S3 backend, bypassing Gitea.
            Requires the S3 endpoint to be accessible from clients.
          '';
        };

        externalEndpoint = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          example = "blizzard.mole-delta.ts.net:9323";
          description = ''
            External S3 endpoint for clients when using serveDirect.
            If null, uses the same as endpoint.
            Use this when Gitea connects via localhost but clients need Tailscale access.
          '';
        };
      };

    };

    disableRegistration = lib.mkOption {
      type = lib.types.bool;
      default = true;
    };

    oidc.enable = lib.mkEnableOption ''
      coexistence settings for a manually registered Pocket ID authentication source
    '';

    ssh = {
      enable = lib.mkEnableOption "Gitea built-in SSH server";

      domain = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Public SSH hostname advertised to clients (SSH_DOMAIN). Defaults to the HTTP domain when null.";
        example = "ssh-git.example.com";
      };

      listenHost = lib.mkOption {
        type = lib.types.str;
        default = "0.0.0.0";
        description = "Address the built-in SSH server binds to (SSH_LISTEN_HOST).";
      };

      listenPort = lib.mkOption {
        type = lib.types.port;
        default = 2222;
        description = "Port the built-in SSH server listens on (SSH_LISTEN_PORT).";
      };
    };

    reverseProxy = traefikLib.mkReverseProxyOptions {
      name = "gitea";
      defaults.enable = false;
    };

    settings = lib.mkOption {
      type = lib.types.attrs;
      default = { };
      description = "Additional Gitea settings (see https://docs.gitea.io/en-us/config-cheat-sheet/).";
    };
  };

  config = lib.mkIf cfg.enable {
    services.gitea = {
      enable = true;
      inherit (cfg) stateDir;
      repositoryRoot = lib.mkIf (cfg.repositoryRoot != null) cfg.repositoryRoot;

      database = {
        inherit (cfg.database) type createDatabase;
      };

      lfs.enable = cfg.lfs.enable;

      settings = lib.mkMerge [
        {
          server = {
            PUBLIC_URL_DETECTION = "auto";

            ROOT_URL = lib.mkIf (
              cfg.reverseProxy.enable && cfg.reverseProxy.domain != null
            ) "https://${cfg.reverseProxy.domain}/";
            HTTP_PORT = cfg.port;

            LFS_START_SERVER = lib.mkIf cfg.lfs.enable true;

            START_SSH_SERVER = lib.mkIf cfg.ssh.enable true;
            SSH_LISTEN_HOST = lib.mkIf cfg.ssh.enable cfg.ssh.listenHost;
            SSH_LISTEN_PORT = lib.mkIf cfg.ssh.enable cfg.ssh.listenPort;
            SSH_DOMAIN = lib.mkIf (cfg.ssh.enable && cfg.ssh.domain != null) cfg.ssh.domain;
          };

          repository = {
            ENABLE_PUSH_CREATE_USER = true;
            ENABLE_PUSH_CREATE_ORG = true;
          };

          service.DISABLE_REGISTRATION = cfg.disableRegistration;

          session.COOKIE_SECURE = lib.mkDefault true;
        }
        (lib.mkIf (cfg.lfs.enable && cfg.lfs.s3Backend.enable) {
          lfs = {
            STORAGE_TYPE = "minio";
            MINIO_ENDPOINT = cfg.lfs.s3Backend.endpoint;
            MINIO_BUCKET = cfg.lfs.s3Backend.bucket;
            MINIO_USE_SSL = cfg.lfs.s3Backend.useSSL;
            SERVE_DIRECT = cfg.lfs.s3Backend.serveDirect;
            # SeaweedFS requires path-style bucket lookup
            MINIO_BUCKET_LOOKUP_TYPE = "path";
            MINIO_EXTERNAL_ENDPOINT = lib.mkIf (
              cfg.lfs.s3Backend.serveDirect && cfg.lfs.s3Backend.externalEndpoint != null
            ) cfg.lfs.s3Backend.externalEndpoint;
          };
        })
        (lib.recursiveUpdate cfg.settings (
          lib.optionalAttrs cfg.oidc.enable {
            oauth2_client = {
              ENABLE_AUTO_REGISTRATION = true;
              ACCOUNT_LINKING = "login";
            };
            service = {
              ENABLE_PASSWORD_SIGNIN_FORM = true;
              ENABLE_BASIC_AUTHENTICATION = true;
              ENABLE_PASSKEY_AUTHENTICATION = true;
              REQUIRE_EXTERNAL_REGISTRATION_PASSWORD = false;
            };
          }
        ))
      ];
    };

    systemd.services.gitea.serviceConfig = lib.mkIf (useS3Creds || useLfsJwt) {
      RuntimeDirectory = "gitea";
      ExecStartPre = lib.mkAfter [ "${preStartScript}" ];
      EnvironmentFile = lib.mkAfter [ "-${envFile}" ];
    };

    networking.firewall = lib.mkIf cfg.openFirewall {
      allowedTCPPorts = [ cfg.port ] ++ lib.optional cfg.ssh.enable cfg.ssh.listenPort;
    };

    services.traefik.dynamic.files.gitea = traefikLib.mkTraefikDynamicConfig {
      name = "gitea";
      inherit cfg config;
      inherit (cfg) port;
      defaultMiddlewares = [
        "security-headers"
        "gitea-xfp-https"
      ];
      extraDynamicConfig = {
        middlewares."gitea-xfp-https".headers.customRequestHeaders = {
          "X-Forwarded-Proto" = "https";
        };
      };
    };

    assertions = [
      {
        assertion = !cfg.reverseProxy.enable || cfg.reverseProxy.domain != null;
        message = "sys.services.gitea.reverseProxy.domain must be set when reverseProxy is enabled";
      }
      {
        assertion = !cfg.reverseProxy.cfTunnel.enable || cfg.reverseProxy.enable;
        message = "sys.services.gitea.reverseProxy.enable must be true when cfTunnel.enable is true";
      }
      (traefikLib.mkCfTunnelAssertion {
        name = "gitea";
        inherit cfg;
      })
      {
        assertion = !cfg.lfs.s3Backend.enable || cfg.lfs.s3Backend.endpoint != null;
        message = "sys.services.gitea.lfs.s3Backend.endpoint must be set when s3Backend.enable is true";
      }
      {
        assertion = !cfg.lfs.s3Backend.enable || cfg.lfs.enable;
        message = "sys.services.gitea.lfs.enable must be true when s3Backend.enable is true";
      }
      {
        assertion =
          !cfg.lfs.s3Backend.enable
          || (cfg.lfs.s3Backend.accessKeyFile != null && cfg.lfs.s3Backend.secretAccessKeyFile != null);
        message = "sys.services.gitea.lfs.s3Backend.accessKeyFile and secretAccessKeyFile must be set when s3Backend.enable is true";
      }
    ];

    warnings = lib.optional cfg.lfs.s3Backend.enable ''
      Gitea LFS S3 backend is enabled. LFS storage is now on SeaweedFS at ${cfg.lfs.s3Backend.endpoint}
      bucket: ${cfg.lfs.s3Backend.bucket}
    '';
  };
}
