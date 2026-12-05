{ pkgs }:
let
  inherit (pkgs) lib;
  providerId = "01HFVBY12TMNTYTBV8W921M5FA";
  evaluate =
    settings:
    (import (pkgs.path + "/nixos/lib/eval-config.nix") {
      inherit pkgs;
      system = pkgs.stdenv.hostPlatform.system;
      modules = [
        ../modules/services/gitea.nix
        ../modules/services/matrix-authentication-service.nix
        ../modules/services/traefik.nix
        {
          system.stateVersion = "26.11";
          sys.services = lib.recursiveUpdate {
            gitea = {
              enable = true;
              lfs.enable = false;
            };
            matrix-authentication-service = {
              enable = true;
              publicBaseUrl = "https://matrix.example.test/";
              issuer = "https://matrix.example.test/";
              database.createLocally = false;
              email = {
                from = "auth@example.test";
                replyTo = "auth@example.test";
                transport = "blackhole";
              };
            };
          } settings;
          systemd.services.synthetic-oidc-secrets.serviceConfig = {
            Type = "oneshot";
            ExecStart = "${pkgs.coreutils}/bin/true";
            RemainAfterExit = true;
          };
        }
      ];
    }).config;
  enabledSettings = {
    gitea = {
      oidc.enable = true;
      settings = {
        oauth2_client.ACCOUNT_LINKING = "auto";
        service = {
          ENABLE_PASSWORD_SIGNIN_FORM = false;
          ENABLE_BASIC_AUTHENTICATION = false;
          ENABLE_PASSKEY_AUTHENTICATION = false;
          REQUIRE_EXTERNAL_REGISTRATION_PASSWORD = true;
        };
      };
    };
    matrix-authentication-service = {
      oidc = {
        enable = true;
        inherit providerId;
        callbackUrl = "https://matrix.example.test/upstream/callback/${providerId}";
        issuer = "https://id.example.test";
        clientId = "synthetic-mas-client";
        clientSecretFile = "/run/synthetic/mas-upstream-client-secret";
        tokenEndpointAuthMethod = "client_secret_basic";
        credentialUnits = [ "synthetic-oidc-secrets.service" ];
        acceptProviderEmailTrust = true;
      };
      settings = {
        http = {
          public_base = "https://wrong.example.test/";
          issuer = "http://wrong.example.test/";
        };
        account = {
          password_registration_enabled = true;
          password_change_allowed = false;
        };
        passwords.enabled = false;
      };
    };
  };
  cfg = evaluate enabledSettings;
  disabled = evaluate { };
  mas = cfg.systemd.services.matrix-authentication-service;
  base = builtins.fromJSON (
    builtins.readFile cfg.environment.etc."matrix-authentication-service/config.json".source
  );
  disabledBase = builtins.fromJSON (
    builtins.readFile disabled.environment.etc."matrix-authentication-service/config.json".source
  );
  provider = lib.last base.upstream_oauth2.providers;
  changed =
    patch:
    evaluate (
      lib.recursiveUpdate enabledSettings {
        matrix-authentication-service = patch;
      }
    );
  baseFor =
    config:
    builtins.fromJSON (
      builtins.readFile config.environment.etc."matrix-authentication-service/config.json".source
    );
  failedAssertion =
    text: config: lib.any (a: !a.assertion && lib.hasInfix text a.message) config.assertions;
  invalidProvider =
    patch:
    !(builtins.tryEval (
      builtins.deepSeq (baseFor (changed {
        oidc = patch;
      })) true
    )).success;
  otherProvider = {
    id = "01HFVBY12TMNTYTBV8W921M5FB";
    issuer = "https://other.example.test";
    client_id = "other-client";
    token_endpoint_auth_method = "none";
  };
  withOther = baseFor (changed {
    settings.upstream_oauth2.providers = [ otherProvider ];
  });
  cases = {
    giteaDisabledByDefault = !(disabled.services.gitea.settings ? oauth2_client);
    giteaAuthenticatedLinking = cfg.services.gitea.settings.oauth2_client.ACCOUNT_LINKING == "login";
    giteaAutoRegistration = cfg.services.gitea.settings.oauth2_client.ENABLE_AUTO_REGISTRATION;
    giteaNoExtraRegistrationPassword =
      !cfg.services.gitea.settings.service.REQUIRE_EXTERNAL_REGISTRATION_PASSWORD;
    giteaRecoveryCoexistence =
      cfg.services.gitea.settings.service.ENABLE_PASSWORD_SIGNIN_FORM
      && cfg.services.gitea.settings.service.ENABLE_BASIC_AUTHENTICATION
      && cfg.services.gitea.settings.service.ENABLE_PASSKEY_AUTHENTICATION;
    masDisabledByDefault =
      !(disabledBase ? upstream_oauth2)
      &&
        (disabled.systemd.services.matrix-authentication-service.serviceConfig.LoadCredential or [ ])
        == [ ];
    stableProviderAndClient = provider.id == providerId && provider.client_id == "synthetic-mas-client";
    callbackUsesEffectiveBase =
      base.http.public_base == "https://matrix.example.test/"
      && base.http.issuer == "https://matrix.example.test/";
    strictDiscoveryAndPkce = provider.discovery_mode == "oidc" && provider.pkce_method == "always";
    noAutomaticConflictLink =
      provider.claims_imports.localpart.on_conflict == "fail"
      && provider.claims_imports.localpart.action == "require"
      && !provider.claims_imports.skip_confirmation;
    localpartFromUsername =
      provider.claims_imports.localpart.template == "{{ user.preferred_username | lower }}";
    emailTrustExplicit = provider.claims_imports.email.action == "require";
    passwordRecoveryCoexistence =
      base.passwords.enabled
      && !base.account.password_registration_enabled
      && base.account.password_change_allowed;
    separateRuntimeCredential =
      !(provider ? client_secret)
      && provider.client_secret_file == "/run/synthetic/mas-upstream-client-secret"
      && lib.elem "/run/synthetic/mas-upstream-client-secret" mas.serviceConfig.ReadOnlyPaths;
    producerBeforeConsumer =
      lib.elem "synthetic-oidc-secrets.service" mas.after
      && lib.elem "synthetic-oidc-secrets.service" mas.requires;
    existingProvidersPreserved = lib.head withOther.upstream_oauth2.providers == otherProvider;
    insecureIssuerRejected = invalidProvider { issuer = "http://id.example.test"; };
    invalidUlidRejected = invalidProvider { providerId = "not-a-ulid"; };
    storeSecretRejected =
      !(builtins.tryEval (
        builtins.deepSeq
          (changed { oidc.clientSecretFile = "/nix/store/synthetic-secret"; })
          .systemd.services.matrix-authentication-service.serviceConfig.ReadOnlyPaths
          true
      )).success;
    callbackMismatchRejected = failedAssertion "MAS OIDC callback" (changed {
      oidc.callbackUrl = "https://wrong.example.test/upstream/callback/${providerId}";
    });
    emailTrustMustBeAcknowledged = failedAssertion "MAS OIDC email" (changed {
      oidc.acceptProviderEmailTrust = false;
    });
    producerMustExist = failedAssertion "MAS OIDC credential" (changed {
      oidc.credentialUnits = [ "missing-producer.service" ];
    });
    duplicateProviderRejected = failedAssertion "MAS OIDC provider" (changed {
      settings.upstream_oauth2.providers = [ (otherProvider // { id = providerId; }) ];
    });
    passwordDisableRejected = failedAssertion "MAS OIDC coexistence" (changed {
      passwords.enabled = false;
    });
  };
  failedCases = lib.attrNames (lib.filterAttrs (_: passed: !passed) cases);
in
assert lib.assertMsg (
  failedCases == [ ]
) "Gitea/MAS OIDC preparation contracts failed: ${lib.concatStringsSep ", " failedCases}";
pkgs.runCommand "identity-oidc-tests"
  {
    nativeBuildInputs = [
      pkgs.matrix-authentication-service
      (pkgs.python3.withPackages (p: [ p.pyyaml ]))
    ];
    SSL_CERT_FILE = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
    passthru = { inherit cases; };
  }
  ''
    # The real parser checks synthetic configuration without starting MAS,
    # connecting to a database/provider, or modifying application state.
    mas-cli config generate > generated.yaml
    python3 -B - ${cfg.environment.etc."matrix-authentication-service/config.json".source} <<'PY'
    import json
    import pathlib
    import sys
    import yaml
    generated = yaml.safe_load(pathlib.Path("generated.yaml").read_text())
    base = json.loads(pathlib.Path(sys.argv[1]).read_text())
    generated.update(base)
    generated["matrix"]["secret"] = "synthetic-synapse-secret"
    generated["clients"] = []
    pathlib.Path("config.json").write_text(json.dumps(generated))
    PY
    mas-cli config check --config config.json
    touch "$out"
  ''
