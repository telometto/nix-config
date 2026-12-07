{
  lib,
  config,
  pkgs,
  ...
}:
let
  cfg = config.sys.services.grafana;
  prometheusPlugin = pkgs.callPackage ../../packages/grafana-prometheus { };
  traefikLib = import ../../lib/traefik.nix { inherit lib; };
  hasDefaultDatasource = lib.any (
    datasource: datasource.isDefault or false
  ) cfg.provision.datasources;
  httpsUrl = lib.types.strMatching "https://[^[:space:]]+";
  sopsUsesSystemdActivation = config.sops.useSystemdActivation or false;
  oidcCredentialUnits = lib.optional sopsUsesSystemdActivation "sops-install-secrets.service";
  oidcSettings = lib.optionalAttrs cfg.oidc.enable {
    server.root_url = cfg.oidc.rootUrl;
    auth = {
      disable_login_form = false;
      oauth_allow_insecure_email_lookup = false;
    };
    "auth.basic".enabled = true;
    "auth.generic_oauth" = {
      enabled = true;
      name = "Pocket ID";
      client_id = cfg.oidc.clientId;
      client_secret = "$__file{/run/credentials/grafana.service/oidc-client-secret}";
      auth_url = cfg.oidc.authUrl;
      token_url = cfg.oidc.tokenUrl;
      api_url = cfg.oidc.apiUrl;
      scopes = "openid email profile groups";
      allowed_groups = lib.concatStringsSep " " cfg.oidc.allowedGroups;
      groups_attribute_path = "groups";
      allow_sign_up = true;
      auto_login = false;
      skip_org_role_sync = true;
      allow_assign_grafana_admin = false;
      tls_skip_verify_insecure = false;
      use_pkce = true;
      use_refresh_token = false;
    };
  };
in
{
  options.sys.services.grafana = {
    enable = lib.mkEnableOption "Grafana visualization and dashboarding";

    port = lib.mkOption {
      type = lib.types.port;
      default = 3000;
      description = "Port on which Grafana listens";
    };

    addr = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1";
      description = "Address on which Grafana listens";
    };

    domain = lib.mkOption {
      type = lib.types.str;
      default = "localhost";
      description = "The public facing domain name used to access Grafana from a browser";
    };

    openFirewall = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Open firewall for Grafana port";
    };

    provision = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Enable declarative provisioning of datasources and dashboards";
      };

      datasources = lib.mkOption {
        type = lib.types.listOf lib.types.attrs;
        default = [ ];
        description = "Declaratively provisioned datasources";
        example = lib.literalExpression ''
          [
            {
              name = "Prometheus";
              type = "prometheus";
              url = "http://localhost:9090";
              isDefault = true;
            }
          ]
        '';
      };

      deleteDatasources = lib.mkOption {
        type = lib.types.listOf lib.types.attrs;
        default = [ ];
        description = "Datasource deletion rules to run before provisioning datasources";
        example = lib.literalExpression ''
          [
            {
              name = "Prometheus";
              orgId = 1;
            }
          ]
        '';
      };

      dashboards = lib.mkOption {
        type = lib.types.attrsOf lib.types.path;
        default = { };
        description = "Declaratively provisioned dashboards as name-path pairs";
        example = lib.literalExpression ''
          {
            "node-exporter" = ./dashboards/node-exporter.json;
          }
        '';
      };
    };

    plugins = lib.mkOption {
      type = lib.types.listOf lib.types.package;
      default = [ ];
      description = "Additional Grafana plugins to install";
      example = lib.literalExpression "[ pkgs.grafanaPlugins.grafana-clock-panel ]";
    };

    disableTelemetry = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Disable Grafana phone-home telemetry";
    };

    subPath = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = ''
        URL subpath for Grafana when behind a reverse proxy.
        Example: "/grafana" will make Grafana accessible at https://domain.com/grafana/
      '';
      example = "/grafana";
    };

    extraSettings = lib.mkOption {
      type = lib.types.attrs;
      default = { };
      description = "Additional settings to merge into services.grafana.settings";
      example = lib.literalExpression ''
        {
          security = {
            admin_password = "$__file{/run/secrets/grafana-admin-password}";
          };
        }
      '';
    };

    oidc = {
      enable = lib.mkEnableOption "Generic OAuth coexistence with local Grafana recovery login";
      rootUrl = lib.mkOption {
        type = httpsUrl;
        description = "Exact HTTPS browser root including trailing slash; determines the instance callback.";
      };
      authUrl = lib.mkOption {
        type = httpsUrl;
        description = "Authorization endpoint from the reviewed provider discovery document.";
      };
      tokenUrl = lib.mkOption {
        type = httpsUrl;
        description = "Token endpoint from the reviewed provider discovery document.";
      };
      apiUrl = lib.mkOption {
        type = httpsUrl;
        description = "UserInfo endpoint from the reviewed provider discovery document.";
      };
      clientId = lib.mkOption {
        type = lib.types.strMatching ".+";
        description = "Independent public client ID for this Grafana instance.";
      };
      clientSecretFile = lib.mkOption {
        type = lib.types.addCheck lib.types.str (
          path: lib.hasPrefix "/" path && !(lib.hasPrefix "/nix/store/" path) && !(lib.hasInfix "\n" path)
        );
        description = "Runtime client-secret path outside the store. Its producer must restart grafana.service on rotation.";
      };
      allowedGroups = lib.mkOption {
        type = lib.types.addCheck (lib.types.listOf (lib.types.strMatching "[a-zA-Z0-9_-]+")) (
          groups: groups != [ ]
        );
        description = "Explicit admitted provider groups for this instance; missing/nonmatching claims deny access.";
      };
    };

    reverseProxy = traefikLib.mkReverseProxyOptions { name = "grafana"; };
  };

  config = lib.mkIf cfg.enable {
    services.grafana = {
      enable = true;
      # Prometheus is a separate plugin in current Grafana releases. Supply its
      # backend declaratively because automatic plugin downloads are disabled.
      declarativePlugins = [ prometheusPlugin ] ++ cfg.plugins;

      settings = lib.recursiveUpdate (lib.recursiveUpdate {
        server = {
          http_addr = cfg.addr;
          http_port = cfg.port;
          inherit (cfg) domain;
          enforce_domain = true;
          enable_gzip = true;
        }
        // lib.optionalAttrs (cfg.subPath != null) {
          root_url = "https://${cfg.domain}${cfg.subPath}/";
          serve_from_sub_path = true;
        };

        security.secret_key = "$__file{${
          config.sys.secrets.grafanaSecretKeyFile or "/run/secrets/grafana-secret-key"
        }}";

        analytics.reporting_enabled = !cfg.disableTelemetry;
      } cfg.extraSettings) oidcSettings;

      provision = lib.mkIf cfg.provision.enable {
        enable = true;

        datasources.settings = {
          apiVersion = 1;
          deleteDatasources =
            lib.optionals (config.sys.services.prometheus.enable or false) [
              {
                name = "Prometheus";
                orgId = 1;
              }
            ]
            ++ cfg.provision.deleteDatasources;
          datasources =
            lib.optionals (config.sys.services.prometheus.enable or false) [
              {
                name = "Prometheus";
                uid = "prometheus";
                type = "prometheus";
                url = "http://${config.sys.services.prometheus.listenAddress}:${toString config.sys.services.prometheus.port}";
                isDefault = !hasDefaultDatasource;
                editable = false;
              }
            ]
            ++ cfg.provision.datasources;
        };

        dashboards.settings = lib.mkIf (cfg.provision.dashboards != { }) {
          apiVersion = 1;
          providers = [
            {
              name = "default";
              options.path = "/etc/grafana-dashboards";
              disableDeletion = true;
              editable = false;
            }
          ];
        };
      };
    };

    environment.etc = lib.mapAttrs' (name: path: {
      name = "grafana-dashboards/${name}.json";
      value.source = path;
    }) cfg.provision.dashboards;

    networking.firewall.allowedTCPPorts = lib.mkIf cfg.openFirewall [ cfg.port ];

    systemd.services.grafana = lib.mkIf cfg.oidc.enable {
      # Activation-script mode installs secrets before services start and has no producer unit.
      after = oidcCredentialUnits;
      requires = oidcCredentialUnits;
      serviceConfig.LoadCredential = [ "oidc-client-secret:${cfg.oidc.clientSecretFile}" ];
    };

    services.traefik.dynamic.files.grafana = traefikLib.mkTraefikDynamicConfig {
      name = "grafana";
      inherit cfg config;
      inherit (cfg) port;
    };

    assertions = [
      {
        assertion =
          !cfg.oidc.enable || !sopsUsesSystemdActivation || config.systemd.services ? sops-install-secrets;
        message = "Grafana OIDC with SOPS systemd activation requires a declared sops-install-secrets.service; declare its runtime client secret.";
      }
      {
        assertion =
          !cfg.oidc.enable
          ||
            cfg.oidc.rootUrl == "https://${cfg.domain}${lib.optionalString (cfg.subPath != null) cfg.subPath}/";
        message = "Grafana OIDC rootUrl must match the configured domain/subPath and end in /; register that exact login/generic_oauth callback.";
      }
      (traefikLib.mkCfTunnelAssertion {
        name = "grafana";
        inherit cfg;
      })
    ];
  };
}
