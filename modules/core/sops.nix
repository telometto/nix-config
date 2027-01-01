# Automatically imported
{
  lib,
  config,
  inputs,
  pkgs,
  ...
}:
let
  inherit (config.networking) hostName;
  inherit (config.sops) placeholder;
  secretPath = name: toString config.sops.secrets.${name}.path;
  sysServices = config.sys.services or { };

  # Helper: only include secrets/config when condition is true
  whenEnabled = condition: attrs: lib.optionalAttrs condition attrs;

  # Service enablement checks
  hasTailscale = config.services.tailscale.enable or false;
  hasBorg = config.services.borgbackup.jobs != { };
  hasPaperless = config.services.paperless.enable or false;
  hasSearx = config.services.searx.enable or false;
  glanceKeys = lib.optionals (sysServices.glance.enable or false) (
    sysServices.glance.secretNames or [ ]
  );
  hasGrafana = sysServices.grafana.enable or false;
  hasGrafanaCloud = sysServices.grafanaCloud.enable or false;
  hasVictoriaMetrics = sysServices.victoriametrics.enable or false;
  hasVictoriaMetricsRemoteWrite = sysServices.victoriametricsRemoteWrite.enable or false;
  hasCloudflared = sysServices.cloudflared.enable or false;
  hasCrowdsec = config.services.crowdsec.enable or false;
  hasCloudflareAccessIpUpdater = sysServices.cloudflareAccessIpUpdater.enable or false;
  hasCloudflareMetrics = sysServices.cloudflareMetrics.enable or false;
  hasUps = sysServices.ups.enable or false;
  hasGitea = sysServices.gitea.enable or false;
  hasSeaweedfs = sysServices.seaweedfs.enable or false;
  hasWireguard = sysServices.wireguard.enable or false;
  hasFirefox = sysServices.firefox.enable or false;
  hasBrave = sysServices.brave.enable or false;
  hasPushover = sysServices.grafanaPushover.enable or false;
  hasScrutiny = sysServices.scrutiny.enable or false;
  hasCrossSeed = sysServices.cross-seed.enable or false;
  hasRustdesk = sysServices.rustdeskUnattended.enable or false;

  # Host-specific checks
  isKaizer = hostName == "kaizer";
  isBlizzard = hostName == "blizzard";
  isSnowfall = hostName == "snowfall";
in

{
  imports = [ (inputs.nix-secrets.nixosModules.sopsFileRouting or { }) ];

  sops = {
    defaultSopsFile = lib.mkDefault inputs.nix-secrets.secrets.secretsFile;
    defaultSopsFormat = lib.mkDefault "yaml";
    age = {
      sshKeyPaths = lib.mkDefault [ "/etc/ssh/ssh_host_ed25519_key" ];
      keyFile = lib.mkDefault "/var/lib/sops-nix/key.txt";
      generateKey = lib.mkDefault true;
    };

    # Secrets: only defined when their corresponding service is enabled
    secrets =
      # Base secrets (always available for nix commands, git auth, etc.)
      {
        "system/hashedPw" = { };
        "tokens/github-ns" = { };
        "tokens/gitlab-fa" = { };
        "tokens/gitlab-ns" = { };
      }
      # Service-specific secrets
      // whenEnabled hasTailscale {
        "general/tsKeyFilePath" = { };
      }
      // whenEnabled (hasTailscale && isKaizer) {
        "external/kaizer_tsKey" = { };
      }
      // whenEnabled (hasRustdesk && isKaizer) {
        "rustdesk/blizzard_server_public_key" = {
          sopsFile = inputs.nix-secrets.secrets.rustdeskFile;
          mode = "0400";
          restartUnits = [ "rustdesk.service" ];
        };
      }
      // whenEnabled hasBorg {
        "general/borgKeyFilePath" = { };
        "general/borgRepo" = { };
      }
      // whenEnabled hasPaperless {
        "general/paperlessKeyFilePath" = { };
      }
      // whenEnabled hasSearx {
        "general/searxSecretKey" = { };
      }
      // lib.genAttrs (map (key: "glance/${key}") glanceKeys) (_: {
        sopsFile = inputs.nix-secrets.secrets.glanceFile;
        mode = "0400";
        restartUnits = [ "glance.service" ];
      })
      // whenEnabled hasGrafana {
        "grafana/secret_key" = {
          owner = "grafana";
          group = "grafana";
          mode = "0440";
        };
      }
      // whenEnabled (hasVictoriaMetrics || hasVictoriaMetricsRemoteWrite) {
        # Shared by the protected Blizzard endpoint and its Prometheus writers.
        # The value itself lives in the private nix-secrets flake.
        "victoriametrics/remote_write_password" = {
          owner = "root";
          group = "monitoring-credentials";
          mode = "0440";
        };
      }
      // whenEnabled hasGrafanaCloud {
        "grafana/cloud/api_key" = { };
        "grafana/cloud/username" = { };
        "grafana/cloud/remote_write_url" = { };
      }
      // whenEnabled (hasCloudflared && isBlizzard) {
        "cloudflare/blizzard_creds" = { };
      }
      // whenEnabled (hasCloudflared && isSnowfall) {
        "cloudflare/snowfall_creds" = { };
      }
      // whenEnabled hasCrowdsec {
        "crowdsec/traefik_bouncer" = {
          mode = "0400";
          owner = "root";
          group = "root";
        };
        "crowdsec/firewall_bouncer" = { };
        "crowdsec/console_token" = { };
      }
      // whenEnabled hasCloudflareAccessIpUpdater {
        "cloudflare/access_api_token" = { };
        "cloudflare/policyId" = { };
      }
      // whenEnabled (hasCloudflareAccessIpUpdater || hasCloudflareMetrics) {
        "cloudflare/accountId" = { };
      }
      // whenEnabled hasCloudflareMetrics {
        "cloudflare/metrics_api_token" = { };
        "cloudflare/access_owner_emails" = { };
      }
      # UPS monitoring password (for NUT upsmon)
      // whenEnabled hasUps {
        "ups/upsmon_password" = {
          mode = "0440";
          owner = "nutmon";
          group = "nutmon";
        };
      }
      # Gitea LFS JWT secret
      // whenEnabled hasGitea {
        "gitea/lfs_jwt_secret" = {
          mode = "0440";
          owner = "gitea";
          group = "gitea";
        };
      }
      # SeaweedFS S3 credentials
      // whenEnabled hasSeaweedfs {
        "seaweedfs/access_key" = {
          mode = "0400";
          owner = "root";
          group = "root";
        };
        "seaweedfs/secret_key" = {
          mode = "0400";
          owner = "root";
          group = "root";
        };
      }
      # WireGuard private key
      // whenEnabled hasWireguard {
        "wireguard/privatekey" = {
          mode = "0400";
          owner = "root";
          group = "root";
        };
      }
      # Firefox container credentials
      // whenEnabled hasFirefox {
        "firefox/user" = { };
        "firefox/password" = { };
      }
      # Brave container credentials
      // whenEnabled hasBrave {
        "brave/user" = { };
        "brave/password" = { };
      }
      # Pushover notification credentials (owned by Grafana)
      // whenEnabled hasPushover {
        "pushover/api_token" = {
          owner = "grafana";
          group = "grafana";
          mode = "0440";
        };
        "pushover/user_key" = {
          owner = "grafana";
          group = "grafana";
          mode = "0440";
        };
      }
      // whenEnabled hasCrossSeed {
        "cross-seed/settings" = {
          owner = "root";
          group = "root";
          mode = "0400";
          restartUnits = [ "cross-seed.service" ];
        };
      }
      // whenEnabled hasScrutiny {
        "scrutiny/token" = {
          owner = "root";
          group = "root";
          mode = "0400";
          restartUnits = [ "scrutiny.service" ];
        };
      };

    # Templates for combining secrets (only created when needed)
    templates = {
      "access-tokens".content = ''
        access-tokens = "github.com=${placeholder."tokens/github-ns"}"

        extra-access-tokens = "gitlab.com=${placeholder."tokens/gitlab-ns"}" "gitlab.com=${placeholder."tokens/gitlab-fa"}"
      '';
    }
    // whenEnabled hasScrutiny {
      "scrutiny-environment" = {
        content = ''
          SCRUTINY_WEB_INFLUXDB_TOKEN=${placeholder."scrutiny/token"}
        '';
        owner = "root";
        group = "root";
        mode = "0400";
      };
    }
    // whenEnabled hasGrafanaCloud {
      "grafana-cloud-config".content = ''
        GRAFANA_CLOUD_USERNAME=${placeholder."grafana/cloud/username"}
        GRAFANA_CLOUD_REMOTE_WRITE_URL=${placeholder."grafana/cloud/remote_write_url"}
      '';
    };
  };

  # Bridge SOPS -> sys.secrets (legacy path mapping) as runtime path strings
  # Only expose paths for secrets that are actually defined
  sys.secrets =
    whenEnabled (glanceKeys != [ ]) {
      glanceFiles = lib.genAttrs glanceKeys (key: secretPath "glance/${key}");
    }
    // whenEnabled hasTailscale {
      tsKeyFile = secretPath "general/tsKeyFilePath";
    }
    // whenEnabled (hasTailscale && isKaizer) {
      kaizerTsKey = secretPath "external/kaizer_tsKey";
    }
    // whenEnabled (hasRustdesk && isKaizer) {
      rustdeskServerPublicKeyFile = secretPath "rustdesk/blizzard_server_public_key";
    }
    // whenEnabled hasPaperless {
      paperlessKeyFile = secretPath "general/paperlessKeyFilePath";
    }
    // whenEnabled hasSearx {
      searxSecretKeyFile = secretPath "general/searxSecretKey";
    }
    // whenEnabled hasBorg {
      borgKeyFile = secretPath "general/borgKeyFilePath";
      borgRepo = secretPath "general/borgRepo";
    }
    // whenEnabled hasGrafana {
      grafanaSecretKeyFile = secretPath "grafana/secret_key";
    }
    // whenEnabled hasGrafanaCloud {
      grafanaCloudApiKeyFile = secretPath "grafana/cloud/api_key";
      grafanaCloudUsername = secretPath "grafana/cloud/username";
      grafanaCloudRemoteWriteUrl = secretPath "grafana/cloud/remote_write_url";
    }
    // whenEnabled hasCloudflared (
      if isBlizzard then
        {
          cloudflaredCredentialsFile = secretPath "cloudflare/blizzard_creds";
        }
      else if isSnowfall then
        {
          cloudflaredCredentialsFile = secretPath "cloudflare/snowfall_creds";
        }
      else
        { }
    )
    // whenEnabled hasCrowdsec {
      crowdsecTraefikBouncerTokenFile = secretPath "crowdsec/traefik_bouncer";
      crowdsecFirewallBouncerTokenFile = secretPath "crowdsec/firewall_bouncer";
      crowdsecConsoleTokenFile = secretPath "crowdsec/console_token";
    }
    // whenEnabled hasCloudflareAccessIpUpdater {
      cloudflareAccessApiTokenFile = secretPath "cloudflare/access_api_token";
      cloudflarePolicyIdFile = secretPath "cloudflare/policyId";
    }
    // whenEnabled (hasCloudflareAccessIpUpdater || hasCloudflareMetrics) {
      cloudflareAccountIdFile = secretPath "cloudflare/accountId";
    }
    // whenEnabled hasCloudflareMetrics {
      cloudflareMetricsApiTokenFile = secretPath "cloudflare/metrics_api_token";
      cloudflareAccessOwnerEmailsFile = secretPath "cloudflare/access_owner_emails";
    }
    # UPS monitoring password
    // whenEnabled hasUps {
      upsmonPasswordFile = secretPath "ups/upsmon_password";
    }
    # Gitea LFS JWT secret
    // whenEnabled hasGitea {
      giteaLfsJwtSecretFile = secretPath "gitea/lfs_jwt_secret";
    }
    # SeaweedFS S3 credentials (shared with Gitea LFS S3 backend)
    // whenEnabled hasSeaweedfs {
      seaweedfsAccessKeyFile = secretPath "seaweedfs/access_key";
      seaweedfsSecretAccessKeyFile = secretPath "seaweedfs/secret_key";
    }
    # WireGuard private key
    // whenEnabled hasWireguard {
      wireguardPrivateKeyFile = secretPath "wireguard/privatekey";
    }
    # Firefox container credentials
    // whenEnabled hasFirefox {
      firefoxUser = secretPath "firefox/user";
      firefoxPassword = secretPath "firefox/password";
    }
    # Brave container credentials
    // whenEnabled hasBrave {
      braveUser = secretPath "brave/user";
      bravePassword = secretPath "brave/password";
    }
    # Pushover notification credentials
    // whenEnabled hasPushover {
      pushoverApiTokenFile = secretPath "pushover/api_token";
      pushoverUserKeyFile = secretPath "pushover/user_key";
    }
    // whenEnabled hasCrossSeed {
      crossSeedSettingsFile = secretPath "cross-seed/settings";
    }
    // whenEnabled hasScrutiny {
      scrutinyTokenFile = secretPath "scrutiny/token";
      scrutinyTokenEnvironmentFile = toString config.sops.templates."scrutiny-environment".path;
    };

  environment.systemPackages = with pkgs; [
    age
    sops
  ];
}
