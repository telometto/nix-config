{ pkgs, sopsModule }:
let
  inherit (pkgs) lib;
  evaluateWith =
    options: extraModules:
    (import (pkgs.path + "/nixos/lib/eval-config.nix") {
      inherit pkgs;
      system = pkgs.stdenv.hostPlatform.system;
      modules = [
        ../modules/services/paperless.nix
        ../modules/services/protonmail-bridge.nix
        ../modules/services/traefik.nix
        {
          system.stateVersion = "26.11";
          sys.services = options;
        }
      ]
      ++ extraModules;
    }).config;
  evaluate = options: evaluateWith options [ ];
  exporter = evaluateWith {
    paperless = {
      enable = true;
      secretKeyFile = "/run/synthetic/paperless-key";
    };
  } [ { services.paperless.exporter.enable = true; } ];
  configured = evaluate {
    paperless = {
      enable = true;
      secretKeyFile = "/run/synthetic/paperless-key";
    };
    protonmail-bridge.enable = true;
  };
  disabled = evaluate {
    paperless.enable = false;
    protonmail-bridge.enable = false;
  };
  native = evaluate {
    paperless = {
      enable = true;
      secretKeyFile = null;
    };
  };
  evaluateWithSops =
    useSystemdActivation: extraModules:
    evaluateWith { paperless.enable = true; } (
      [
        sopsModule
        (
          { config, ... }:
          {
            sys.services.paperless.secretKeyFile = lib.mkDefault config.sops.secrets."paperless/key".path;
            sops = {
              inherit useSystemdActivation;
              # Exercise the locked module's actual producer selection without secrets or SOPS tooling.
              package = pkgs.coreutils;
              validationPackage = pkgs.coreutils;
              validateSopsFiles = false;
              defaultSopsFile = pkgs.writeText "paperless-synthetic-secrets.yaml" ''
                paperless:
                  key: synthetic-placeholder
              '';
              secrets."paperless/key" = { };
            };
          }
        )
      ]
      ++ extraModules
    );
  activationScript = evaluateWithSops false [ ];
  systemdSops = evaluateWithSops true [ ];
  unrelatedSops = evaluateWithSops true [
    { sys.services.paperless.secretKeyFile = "/run/independent/paperless-key"; }
  ];
  noSopsSecrets = evaluateWithSops true [
    {
      sops.secrets = lib.mkForce { };
      sys.services.paperless.secretKeyFile = "/run/independent/paperless-key";
    }
  ];
  earlySopsKey = evaluateWithSops true [
    {
      sops.secrets = {
        "paperless/key".neededForUsers = true;
        "unrelated/key" = { };
      };
    }
  ];
  sopsUnit = "sops-install-secrets.service";
  hasNoSopsDependency =
    configuration:
    let
      service = configuration.systemd.services.paperless-secret-environment;
    in
    !(lib.elem sopsUnit service.requires) && !(lib.elem sopsUnit service.after);
  providerContracts = {
    independentFile =
      !(configured.systemd.services ? sops-install-secrets) && hasNoSopsDependency configured;
    activationScript =
      !activationScript.sops.useSystemdActivation
      && activationScript.system.activationScripts.setupSecrets.text != ""
      && !(activationScript.systemd.services ? sops-install-secrets)
      && hasNoSopsDependency activationScript;
    systemdSops =
      systemdSops.systemd.services ? sops-install-secrets
      && lib.elem sopsUnit systemdSops.systemd.services.paperless-secret-environment.requires
      && lib.elem sopsUnit systemdSops.systemd.services.paperless-secret-environment.after;
    unrelatedSops =
      unrelatedSops.systemd.services ? sops-install-secrets && hasNoSopsDependency unrelatedSops;
    noSopsSecrets =
      !(noSopsSecrets.systemd.services ? sops-install-secrets) && hasNoSopsDependency noSopsSecrets;
    earlySopsKey =
      earlySopsKey.systemd.services ? sops-install-secrets && hasNoSopsDependency earlySopsKey;
  };
  failedProviderContracts = builtins.attrNames (
    lib.filterAttrs (_: passed: !passed) providerContracts
  );
  path = "/run/paperless-secret-environment/environment";
  consumers = [
    "paperless-secret-key"
    "paperless-scheduler"
    "paperless-web"
    "paperless-consumer"
    "paperless-task-queue"
  ];
  source = pkgs.linkFarm "runtime-environment-fixtures" [
    {
      name = "lib/runtime-secret-environment.py";
      path = ../lib/runtime-secret-environment.py;
    }
    {
      name = "tests/runtime_secret_environment_test.py";
      path = ./runtime_secret_environment_test.py;
    }
  ];
  fakeGpg = pkgs.writeShellScriptBin "gpg" ''exec ${lib.getExe pkgs.python3} -B ${./proton_bridge_init_test.py} gpg "$@"'';
  fakePass = pkgs.writeShellScriptBin "pass" ''exec ${lib.getExe pkgs.python3} -B ${./proton_bridge_init_test.py} pass "$@"'';
  init = import ../lib/protonmail-bridge-init.nix {
    inherit lib pkgs;
    stateDir = "/build/proton-bridge-fixture/state";
    commands = {
      gpg = "${fakeGpg}/bin/gpg";
      pass = "${fakePass}/bin/pass";
    };
  };
in
assert lib.assertMsg (failedProviderContracts == [ ])
  "Paperless key-file provider contracts failed: ${lib.concatStringsSep ", " failedProviderContracts}";
assert lib.elem "paperless-exporter.service"
  exporter.systemd.services.paperless-secret-environment.requiredBy;
assert
  configured.systemd.services.paperless-web.serviceConfig.ExecStart
  == native.systemd.services.paperless-web.serviceConfig.ExecStart;
assert configured.services.paperless.environmentFile == path;
assert !(configured.services.paperless.settings ? PAPERLESS_SECRET_KEY);
assert builtins.all (
  name: lib.elem path configured.systemd.services.${name}.serviceConfig.EnvironmentFile
) consumers;
assert configured.systemd.services.paperless-secret-environment.partOf == [ ];
assert lib.elem "paperless-secret-key.service"
  configured.systemd.services.paperless-secret-environment.before;
assert configured.systemd.services.paperless-consumer.serviceConfig.PrivateNetwork;
assert !configured.systemd.services.paperless-task-queue.serviceConfig.PrivateNetwork;
assert configured.systemd.services.protonmail-bridge.serviceConfig.StateDirectoryMode == "0700";
assert
  !(disabled.systemd.services ? paperless-secret-environment)
  && !(disabled.systemd.services ? protonmail-bridge);
assert native.services.paperless.environmentFile == null;
assert !(native.systemd.services ? paperless-secret-environment);
pkgs.runCommand "paperless-preparation-tests"
  {
    nativeBuildInputs = with pkgs; [
      python3
      bash
    ];
  }
  ''
    python -B ${source}/tests/runtime_secret_environment_test.py
    export PROTON_INIT_SCRIPT=${init}
    python -B ${./proton_bridge_init_test.py}
    touch "$out"
  ''
