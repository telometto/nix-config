{
  lib,
  config,
  pkgs,
  ...
}:
let
  cfg = config.sys.services.matrix-authentication-service;
  traefikLib = import ../../lib/traefik.nix { inherit lib; };
  webBindAddress =
    if cfg.bindAddress != null then
      cfg.bindAddress
    else if cfg.openFirewall then
      "0.0.0.0"
    else
      "127.0.0.1";

  httpsUrl = lib.types.strMatching "https://[^/@?#[:space:]]+(/[^?#[:space:]]*)?";
  oidcSettings = lib.optionalAttrs cfg.oidc.enable {
    http = {
      public_base = cfg.publicBaseUrl;
      inherit (cfg) issuer;
    };
    passwords.enabled = true;
    account = {
      password_registration_enabled = false;
      password_change_allowed = true;
    };
    upstream_oauth2.providers = (cfg.settings.upstream_oauth2.providers or [ ]) ++ [
      {
        id = cfg.oidc.providerId;
        human_name = "Pocket ID";
        issuer = cfg.oidc.issuer;
        client_id = cfg.oidc.clientId;
        client_secret_file = cfg.oidc.clientSecretFile;
        token_endpoint_auth_method = cfg.oidc.tokenEndpointAuthMethod;
        discovery_mode = "oidc";
        pkce_method = "always";
        scope = "openid email profile";
        claims_imports = {
          skip_confirmation = false;
          localpart = {
            action = "require";
            template = "{{ user.preferred_username | lower }}";
            on_conflict = "fail";
          };
          displayname = {
            action = "suggest";
            template = "{{ user.name }}";
          };
          email = {
            action = "require";
            template = "{{ user.email }}";
          };
        };
      }
    ];
  };

  # Base config without secrets - an external oneshot (e.g. the VM's
  # mas-secret service) must merge decrypted secrets and point
  # runtimeConfigFile at the result.
  baseConfig = lib.recursiveUpdate (lib.recursiveUpdate {
    http = {
      listeners = [
        {
          name = "web";
          resources = [
            { name = "discovery"; }
            { name = "human"; }
            { name = "oauth"; }
            { name = "compat"; }
            { name = "graphql"; }
            { name = "assets"; }
          ];
          binds = [
            {
              address = "${webBindAddress}:${toString cfg.port}";
            }
          ];
          proxy_protocol = false;
        }
        {
          name = "internal";
          resources = [ { name = "health"; } ];
          binds = [
            {
              host = "127.0.0.1";
              port = cfg.healthPort;
            }
          ];
          proxy_protocol = false;
        }
      ];
      trusted_proxies = cfg.trustedProxies;
      public_base = cfg.publicBaseUrl;
      inherit (cfg) issuer;
    };

    database = {
      inherit (cfg.database) uri;
      max_connections = 10;
      min_connections = 0;
      connect_timeout = 30;
      idle_timeout = 600;
      max_lifetime = 1800;
    };

    email = {
      inherit (cfg.email) from transport;
      reply_to = cfg.email.replyTo;
    }
    // lib.optionalAttrs (cfg.email.transport == "smtp") {
      inherit (cfg.email) mode hostname username;
      port = cfg.email.smtpPort;
      # password injected at runtime via runtimeConfigFile
    };

    passwords = {
      inherit (cfg.passwords) enabled;
      schemes = [
        {
          version = 1;
          algorithm = "argon2id";
        }
      ];
      minimum_complexity = cfg.passwords.minimumComplexity;
    };

    matrix = {
      kind = "synapse";
      inherit (cfg.matrix) homeserver endpoint;
      # secret injected at runtime via runtimeConfigFile
    };

    # secrets and clients are injected at runtime via runtimeConfigFile
  } cfg.settings) oidcSettings;

  baseConfigFile = pkgs.writeText "mas-config-base.json" (builtins.toJSON baseConfig);

  runtimeConfigPath =
    if cfg.runtimeConfigFile != null then cfg.runtimeConfigFile else "${baseConfigFile}";
  runtimeConfigReadOnlyPaths = lib.optional (cfg.runtimeConfigFile != null) (
    builtins.dirOf cfg.runtimeConfigFile
  );

  postgresqlPackage = config.services.postgresql.package;
  helperServiceHardening = {
    AmbientCapabilities = "";
    CapabilityBoundingSet = "";
    LockPersonality = true;
    NoNewPrivileges = true;
    PrivateDevices = true;
    PrivateTmp = true;
    ProtectClock = true;
    ProtectControlGroups = true;
    ProtectHome = true;
    ProtectHostname = true;
    ProtectKernelLogs = true;
    ProtectKernelModules = true;
    ProtectKernelTunables = true;
    ProtectSystem = "strict";
    RemoveIPC = true;
    RestrictAddressFamilies = [ "AF_UNIX" ];
    RestrictNamespaces = true;
    RestrictRealtime = true;
    RestrictSUIDSGID = true;
    SystemCallArchitectures = "native";
  };
in
{
  options.sys.services.matrix-authentication-service = {
    enable = lib.mkEnableOption "Matrix Authentication Service (MAS)";

    port = lib.mkOption {
      type = lib.types.port;
      default = 8081;
      description = "Port for the MAS web listener (OIDC, compat, UI).";
    };

    bindAddress = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = ''
        Address on which the MAS web listener binds. When null, the listener
        binds to 127.0.0.1 unless openFirewall is enabled, in which case it
        binds to 0.0.0.0.
      '';
      example = "127.0.0.1";
    };

    healthPort = lib.mkOption {
      type = lib.types.port;
      default = 8082;
      description = "Port for the MAS internal health-check listener.";
    };

    publicBaseUrl = lib.mkOption {
      type = lib.types.str;
      description = "Public-facing base URL of MAS.";
      example = "https://matrix.example.com/";
    };

    issuer = lib.mkOption {
      type = lib.types.str;
      description = "OIDC issuer URL advertised in discovery documents.";
      example = "https://matrix.example.com/";
    };

    database = {
      createLocally = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Create a local PostgreSQL database for MAS.";
      };

      uri = lib.mkOption {
        type = lib.types.str;
        default = "postgresql:///mas?host=/run/postgresql";
        description = "PostgreSQL connection URI.";
      };
    };

    email = {
      from = lib.mkOption {
        type = lib.types.str;
        description = "Sender address for MAS emails.";
        example = ''"Matrix Auth" <auth@example.com>'';
      };

      replyTo = lib.mkOption {
        type = lib.types.str;
        description = "Reply-to address for MAS emails.";
        example = ''"Matrix Auth" <auth@example.com>'';
      };

      transport = lib.mkOption {
        type = lib.types.enum [
          "blackhole"
          "smtp"
        ];
        default = "smtp";
        description = "Email transport - blackhole discards all mail.";
      };

      mode = lib.mkOption {
        type = lib.types.enum [
          "plain"
          "starttls"
          "tls"
        ];
        default = "starttls";
        description = "SMTP connection security mode.";
      };

      hostname = lib.mkOption {
        type = lib.types.str;
        default = "";
        description = "SMTP server hostname.";
      };

      smtpPort = lib.mkOption {
        type = lib.types.port;
        default = 587;
        description = "SMTP server port.";
      };

      username = lib.mkOption {
        type = lib.types.str;
        default = "";
        description = "SMTP authentication username.";
      };
    };

    passwords = {
      enabled = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Enable password-based authentication.";
      };

      minimumComplexity = lib.mkOption {
        type = lib.types.int;
        default = 3;
        description = "Minimum password complexity score (0–4, zxcvbn scale).";
      };
    };

    oidc = {
      enable = lib.mkEnableOption "Pocket ID upstream coexistence with authenticated account linking";
      providerId = lib.mkOption {
        type = lib.types.strMatching "[0-7][0-9A-HJKMNP-TV-Z]{25}";
        description = "Stable public ULID, retained through credential rotation and rollback.";
      };
      callbackUrl = lib.mkOption {
        type = httpsUrl;
        description = "Exact registered public-base/upstream/callback/providerId URL.";
      };
      issuer = lib.mkOption {
        type = httpsUrl;
        description = "Reviewed Pocket ID issuer with strict OIDC discovery.";
      };
      clientId = lib.mkOption {
        type = lib.types.strMatching "[^[:space:]]+";
        description = "Independent MAS upstream client ID, separate from the Synapse client.";
      };
      clientSecretFile = lib.mkOption {
        type = lib.types.addCheck (lib.types.strMatching "/[^[:cntrl:]]+") (
          path: !(lib.hasPrefix "/nix/store/" path)
        );
        description = "Runtime upstream secret outside the store, readable only by MAS and the secret owner.";
      };
      tokenEndpointAuthMethod = lib.mkOption {
        type = lib.types.enum [
          "client_secret_basic"
          "client_secret_post"
        ];
        description = "Client-secret method selected from reviewed provider discovery.";
      };
      credentialUnits = lib.mkOption {
        type = lib.types.addCheck (lib.types.listOf (lib.types.strMatching "[a-zA-Z0-9_.@:-]+[.]service")) (
          units: units != [ ]
        );
        description = "Declared secret producer units required before MAS. Producers must restart MAS after rotation.";
      };
      acceptProviderEmailTrust = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Acknowledge that MAS trusts imported provider email independently of email_verified.";
      };
    };

    matrix = {
      homeserver = lib.mkOption {
        type = lib.types.str;
        default = "127.0.0.1:8008";
        description = "Synapse server_name:port for MAS to contact.";
      };

      endpoint = lib.mkOption {
        type = lib.types.str;
        default = "http://127.0.0.1:8008/";
        description = "Synapse admin API endpoint URL.";
      };
    };

    clientId = lib.mkOption {
      type = lib.types.str;
      default = "0000000000000000000SYNAPSE";
      description = "OIDC client ID that Synapse uses to authenticate against MAS.";
    };

    runtimeConfigFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = ''
        Absolute path to the MAS configuration file used by the service at
        runtime. When null, use the Nix-generated base config. The parent
        directory of a custom path is made read-only in the MAS service
        sandbox; a producer must materialize the file before MAS starts.
      '';
      example = "/run/mas-secret/config.json";
    };

    openFirewall = lib.mkOption {
      type = lib.types.bool;
      default = false;
    };

    trustedProxies = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ "127.0.0.1/32" ];
      description = "CIDR ranges whose forwarded headers MAS is allowed to trust.";
      example = [ "127.0.0.1/32" ];
    };

    reverseProxy = traefikLib.mkReverseProxyOptions {
      name = "matrix-authentication-service";
      defaults.enable = false;
    };

    settings = lib.mkOption {
      type = lib.types.attrs;
      default = { };
      description = "Additional MAS settings merged into the base configuration.";
    };
  };

  config = lib.mkIf cfg.enable {
    users.users.mas = {
      isSystemUser = true;
      group = "mas";
      home = "/var/lib/mas";
      description = "Matrix Authentication Service";
    };
    users.groups.mas = { };

    # Base config (without secrets) - written to /etc so the runtime
    # assembly service can read and merge it with decrypted secrets.
    environment.etc."matrix-authentication-service/config.json" = {
      source = baseConfigFile;
      user = "mas";
      group = "mas";
      mode = "0400";
    };

    # Idempotent DB creation - runs before MAS to ensure the role and
    # database exist even if PostgreSQL was initialised before MAS was added.
    systemd.services.mas-db-init = lib.mkIf cfg.database.createLocally {
      description = "Create MAS PostgreSQL database and role";
      after = [ "postgresql.service" ];
      requires = [ "postgresql.service" ];
      before = [ "matrix-authentication-service.service" ];
      requiredBy = [ "matrix-authentication-service.service" ];
      serviceConfig = helperServiceHardening // {
        Type = "oneshot";
        RemainAfterExit = true;
        User = config.services.postgresql.superUser;
      };
      script = ''
        set -euo pipefail
        ${postgresqlPackage}/bin/psql -tc \
          "SELECT 1 FROM pg_roles WHERE rolname='mas'" | grep -q 1 || \
          ${postgresqlPackage}/bin/psql -c "CREATE ROLE mas WITH LOGIN"
        ${postgresqlPackage}/bin/psql -tc \
          "SELECT 1 FROM pg_database WHERE datname='mas'" | grep -q 1 || \
          ${postgresqlPackage}/bin/psql -c \
            "CREATE DATABASE mas WITH OWNER mas TEMPLATE template0 LC_COLLATE = 'C' LC_CTYPE = 'C'"
      '';
    };

    services.postgresql = lib.mkIf cfg.database.createLocally {
      enable = true;
    };

    systemd.services.matrix-authentication-service = {
      description = "Matrix Authentication Service";
      after =
        (if cfg.database.createLocally then [ "postgresql.service" ] else [ "network-online.target" ])
        ++ [ "network.target" ]
        ++ lib.optionals cfg.oidc.enable cfg.oidc.credentialUnits;
      requires =
        lib.optionals cfg.database.createLocally [ "postgresql.service" ]
        ++ lib.optionals cfg.oidc.enable cfg.oidc.credentialUnits;
      wantedBy = [ "multi-user.target" ];

      serviceConfig = {
        Type = "simple";
        User = "mas";
        Group = "mas";
        ExecStart = "${pkgs.matrix-authentication-service}/bin/mas-cli server --config ${runtimeConfigPath}";
        Restart = "on-failure";
        RestartSec = "5s";

        StateDirectory = "mas";
        StateDirectoryMode = "0700";
        RuntimeDirectory = "mas";
        RuntimeDirectoryMode = "0750";

        # Hardening
        AmbientCapabilities = "";
        CapabilityBoundingSet = "";
        LockPersonality = true;
        NoNewPrivileges = true;
        PrivateDevices = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        ProtectClock = true;
        ProtectControlGroups = true;
        ProtectHostname = true;
        ProtectKernelLogs = true;
        ProtectKernelModules = true;
        ProtectKernelTunables = true;
        ReadOnlyPaths = [
          "/etc/matrix-authentication-service/config.json"
        ]
        ++ runtimeConfigReadOnlyPaths
        ++ lib.optional cfg.oidc.enable cfg.oidc.clientSecretFile;
        ReadWritePaths = [ "/var/lib/mas" ];
        RemoveIPC = true;
        RestrictAddressFamilies = [
          "AF_UNIX"
          "AF_INET"
          "AF_INET6"
        ];
        RestrictNamespaces = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        SystemCallArchitectures = "native";
        UMask = "0077";
      };
    };

    services.traefik.dynamic.files.matrix-authentication-service = traefikLib.mkTraefikDynamicConfig {
      name = "matrix-authentication-service";
      inherit cfg config;
      inherit (cfg) port;
      defaultMiddlewares = [ "security-headers" ];
    };

    networking.firewall = lib.mkIf cfg.openFirewall {
      allowedTCPPorts = [ cfg.port ];
    };

    assertions = [
      {
        assertion =
          !cfg.oidc.enable
          ||
            cfg.oidc.callbackUrl
            == "${lib.removeSuffix "/" cfg.publicBaseUrl}/upstream/callback/${cfg.oidc.providerId}";
        message = "MAS OIDC callback must match the public base URL and stable provider ID";
      }
      {
        assertion = !cfg.oidc.enable || cfg.oidc.acceptProviderEmailTrust;
        message = "MAS OIDC email trust must be explicitly acknowledged before enabling the provider";
      }
      {
        assertion = !cfg.oidc.enable || cfg.passwords.enabled;
        message = "MAS OIDC coexistence requires local passwords until authenticated linking and recovery are accepted";
      }
      {
        assertion =
          !cfg.oidc.enable
          || lib.all (
            unit: builtins.hasAttr (lib.removeSuffix ".service" unit) config.systemd.services
          ) cfg.oidc.credentialUnits;
        message = "MAS OIDC credential producer units must be declared services";
      }
      {
        assertion =
          !cfg.oidc.enable
          || lib.all (provider: (provider.id or null) != cfg.oidc.providerId) (
            cfg.settings.upstream_oauth2.providers or [ ]
          );
        message = "MAS OIDC provider ID must not duplicate a provider in settings";
      }
      {
        assertion = !cfg.reverseProxy.enable || cfg.reverseProxy.domain != null;
        message = "sys.services.matrix-authentication-service.reverseProxy.domain must be set when reverseProxy is enabled";
      }
      {
        assertion = !cfg.reverseProxy.cfTunnel.enable || cfg.reverseProxy.enable;
        message = "sys.services.matrix-authentication-service.reverseProxy.enable must be true when cfTunnel.enable is true";
      }
      {
        assertion =
          !(
            builtins.match ".*[:@].*@.*" cfg.database.uri != null
            || builtins.match ".*password=.*" cfg.database.uri != null
          );
        message = "sys.services.matrix-authentication-service.database.uri must not contain embedded credentials - inject them via runtime secrets instead";
      }
      {
        assertion = cfg.email.transport != "smtp" || (cfg.email.hostname != "" && cfg.email.username != "");
        message = "sys.services.matrix-authentication-service.email.hostname and email.username must be set when email.transport is 'smtp'";
      }
      {
        assertion = cfg.runtimeConfigFile == null || lib.hasPrefix "/" cfg.runtimeConfigFile;
        message = "sys.services.matrix-authentication-service.runtimeConfigFile must be an absolute path when set";
      }
      {
        assertion =
          let
            normalize = url: lib.removeSuffix "/" url;
          in
          normalize cfg.publicBaseUrl == normalize cfg.issuer;
        message = "sys.services.matrix-authentication-service.publicBaseUrl and issuer must match (ignoring trailing slash) for OIDC discovery to work";
      }
      (traefikLib.mkCfTunnelAssertion {
        name = "matrix-authentication-service";
        inherit cfg;
      })
    ];
  };
}
