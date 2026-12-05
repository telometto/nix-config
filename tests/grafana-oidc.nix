{ pkgs, sopsModule }:
let
  inherit (pkgs) lib;
  evaluateWithSops =
    settings: extraModules:
    (import (pkgs.path + "/nixos/lib/eval-config.nix") {
      inherit pkgs;
      system = pkgs.stdenv.hostPlatform.system;
      modules = [
        ../modules/services/grafana.nix
        ../modules/services/traefik.nix
        sopsModule
        {
          system.stateVersion = "26.11";
          sys.services.grafana = settings;
          # Retain the pinned module's real activation defaults and producer declarations.
          # No encrypted input or SOPS tooling is needed for these configuration contracts.
          sops = {
            package = pkgs.coreutils;
            validationPackage = pkgs.coreutils;
            validateSopsFiles = false;
            defaultSopsFile = pkgs.writeText "grafana-oidc-synthetic-secrets.yaml" ''
              grafana-oidc: synthetic-placeholder
            '';
            age.keyFile = "/run/synthetic/age-key";
            secrets = lib.optionalAttrs (settings.oidc.enable or false) {
              grafana-oidc = {
                path = settings.oidc.clientSecretFile;
                restartUnits = [ "grafana.service" ];
              };
            };
          };
        }
      ]
      ++ extraModules;
    }).config;
  evaluate = settings: evaluateWithSops settings [ ];
  settingsFor = name: {
    enable = true;
    domain = "${name}.example.test";
    oidc = {
      enable = true;
      rootUrl = "https://${name}.example.test/";
      clientId = "synthetic-${name}";
      clientSecretFile = "/run/synthetic/grafana-${name}-client-secret";
      authUrl = "https://id.example.test/authorize";
      tokenUrl = "https://id.example.test/api/oidc/token";
      apiUrl = "https://id.example.test/api/oidc/userinfo";
      allowedGroups = [ "oidc-grafana-${name}" ];
    };
    # These broader settings must not weaken the coexistence contract.
    extraSettings = {
      auth = {
        disable_login_form = true;
        oauth_allow_insecure_email_lookup = true;
      };
      "auth.basic".enabled = false;
      "auth.generic_oauth" = {
        skip_org_role_sync = false;
        scopes = "openid email profile";
      };
    };
  };
  instance = name: evaluate (settingsFor name);
  changed = patch: evaluate (lib.recursiveUpdate (settingsFor "negative") patch);
  rejected = cfg: field: !(builtins.tryEval (builtins.deepSeq (oauth cfg).${field} true)).success;
  blizzard = evaluateWithSops (settingsFor "blizzard") [ { sops.useSystemdActivation = true; } ];
  snowfall = instance "snowfall";
  subpath = evaluate (
    lib.recursiveUpdate (settingsFor "subpath") {
      subPath = "/grafana";
      oidc.rootUrl = "https://subpath.example.test/grafana/";
    }
  );
  missingProducer = evaluateWithSops (settingsFor "missing-producer") [
    {
      sops.useSystemdActivation = true;
      sops.secrets = lib.mkForce { };
    }
  ];
  disabled = evaluate { enable = true; };
  off = evaluate { enable = false; };
  oauth = cfg: cfg.services.grafana.settings."auth.generic_oauth";
  cases = {
    insecureEndpointRejected = rejected (changed {
      oidc.authUrl = "http://id.example.test/authorize";
    }) "auth_url";
    storeSecretRejected =
      !(builtins.tryEval (
        builtins.deepSeq
          (changed { oidc.clientSecretFile = "/nix/store/synthetic-secret"; })
          .systemd.services.grafana.serviceConfig.LoadCredential
          true
      )).success;
    emptyAdmissionRejected = rejected (changed { oidc.allowedGroups = [ ]; }) "allowed_groups";
    mismatchedCallbackRejected = lib.any (
      a: !a.assertion && lib.hasPrefix "Grafana OIDC rootUrl" a.message
    ) (changed { oidc.rootUrl = "https://wrong.example.test/"; }).assertions;
    disabledDefault = !(disabled.services.grafana.settings."auth.generic_oauth".enabled or false);
    disabledHasNoOidcCredential =
      !(lib.any (entry: lib.hasPrefix "oidc-client-secret:" entry) (
        disabled.systemd.services.grafana.serviceConfig.LoadCredential or [ ]
      ));
    disabledServiceHasNoUnit = !(off.systemd.services ? grafana);
    independentClients = (oauth blizzard).client_id != (oauth snowfall).client_id;
    independentRoots =
      blizzard.services.grafana.settings.server.root_url == "https://blizzard.example.test/"
      && snowfall.services.grafana.settings.server.root_url == "https://snowfall.example.test/";
    explicitAdmission =
      (oauth blizzard).allowed_groups == "oidc-grafana-blizzard"
      && (oauth blizzard).groups_attribute_path == "groups";
    groupAdmissionRequestsClaim =
      lib.all
        (
          cfg:
          (oauth cfg).groups_attribute_path == "groups"
          && (oauth cfg).allowed_groups != ""
          && lib.elem "groups" (lib.splitString " " (oauth cfg).scopes)
        )
        [
          blizzard
          snowfall
        ];
    validSubpath =
      subpath.services.grafana.settings.server.root_url == "https://subpath.example.test/grafana/"
      && subpath.services.grafana.settings.server.serve_from_sub_path
      && !(lib.any (
        a: !a.assertion && lib.hasPrefix "Grafana OIDC rootUrl" a.message
      ) subpath.assertions);
    activationScriptProducer =
      !snowfall.sops.useSystemdActivation
      && snowfall.system.activationScripts.setupSecrets.text != ""
      && !(snowfall.systemd.services ? sops-install-secrets)
      && !(lib.elem "sops-install-secrets.service" snowfall.systemd.services.grafana.requires)
      && !(lib.elem "sops-install-secrets.service" snowfall.systemd.services.grafana.after);
    systemdProducerOrdering =
      blizzard.sops.useSystemdActivation
      && blizzard.systemd.services ? sops-install-secrets
      && lib.elem "sops-install-secrets.service" blizzard.systemd.services.grafana.requires
      && lib.elem "sops-install-secrets.service" blizzard.systemd.services.grafana.after;
    missingSystemdProducerRejected = lib.any (
      a: !a.assertion && lib.hasPrefix "Grafana OIDC with SOPS systemd activation" a.message
    ) missingProducer.assertions;
    rolesStayLocal =
      (oauth blizzard).skip_org_role_sync && !(oauth blizzard).allow_assign_grafana_admin;
    coexistence =
      !blizzard.services.grafana.settings.auth.disable_login_form
      && blizzard.services.grafana.settings."auth.basic".enabled
      && !(oauth blizzard).auto_login;
    emailLookupDisabled = !blizzard.services.grafana.settings.auth.oauth_allow_insecure_email_lookup;
    transportAndPkce = (oauth blizzard).use_pkce && !(oauth blizzard).tls_skip_verify_insecure;
    runtimeSecretOnly =
      (oauth blizzard).client_secret == "$__file{/run/credentials/grafana.service/oidc-client-secret}"
      && lib.elem "oidc-client-secret:/run/synthetic/grafana-blizzard-client-secret" blizzard.systemd.services.grafana.serviceConfig.LoadCredential;
  };
  failedCases = lib.attrNames (lib.filterAttrs (_: passed: !passed) cases);
in
assert lib.assertMsg (
  failedCases == [ ]
) "Grafana OIDC preparation contracts failed: ${lib.concatStringsSep ", " failedCases}";
pkgs.runCommand "grafana-oidc-tests" { passthru = { inherit cases; }; } ''touch "$out"''
