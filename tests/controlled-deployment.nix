{ pkgs, deployInput }:
let
  inherit (pkgs) lib;
  declare = import ../lib/blizzard-deployment.nix;
  # Public payload packages the real pinned activator but is never activated.
  payload = pkgs.writeShellScriptBin "switch-to-configuration" "exit 0";
  configuration.config = {
    system.build.toplevel = payload;
    boot.loader = {
      systemd-boot.enable = false;
      efi.efiSysMountPoint = "/boot";
    };
  };
  arguments = {
    deployLib = deployInput.lib.${pkgs.stdenv.hostPlatform.system};
    inherit configuration;
    hostname = "192.0.2.1";
    sshUser = "fixture-admin";
  };
  node = declare arguments;
  checks = deployInput.lib.${pkgs.stdenv.hostPlatform.system}.deployChecks { nodes.fixture = node; };
  referenced = declare (arguments // { deployLib.activate.nixos = value: value; });
  runtime =
    (import (pkgs.path + "/nixos/lib/eval-config.nix") {
      inherit pkgs;
      system = pkgs.stdenv.hostPlatform.system;
      modules = [ ../hosts/blizzard/security/deployment.nix ];
    }).config;
  revisionFor =
    self:
    (import (pkgs.path + "/nixos/lib/eval-config.nix") {
      inherit pkgs;
      system = pkgs.stdenv.hostPlatform.system;
      specialArgs.inputs = { inherit self; };
      modules = [ ../modules/core/configuration-revision.nix ];
    }).config.system.configurationRevision;
  cases = {
    existingConfigurationPassedThrough = referenced.profiles.system.path == configuration;
    normalSshPasswordedSudo =
      node.sshUser == "fixture-admin"
      && node.interactiveSudo
      && node.profiles.system.user == "root"
      && !(node ? sudo);
    rootSshRejected = !(builtins.tryEval (declare (arguments // { sshUser = "root"; }))).success;
    boundedRollback =
      node.autoRollback
      && node.magicRollback
      && node.activationTimeout == 600
      && node.confirmTimeout == 60;
    localBuildAndPrivateState = !node.remoteBuild && node.tempPath == "/run/deploy-rs";
    privateStateProvisioned = lib.elem "d ${node.tempPath} 0700 root root -" runtime.systemd.tmpfiles.rules;
    hostKeyAndAgent =
      lib.elem "StrictHostKeyChecking=yes" node.sshOpts && lib.elem "ForwardAgent=no" node.sshOpts;
    exactCleanRevision =
      revisionFor { rev = "1111111111111111111111111111111111111111"; }
      == "1111111111111111111111111111111111111111";
    dirtyRevisionIsNotAccepted = revisionFor { dirtyRev = "1111111-dirty"; } == null;
  };
  source = pkgs.linkFarm "deployment-preparation-public-fixture" [
    {
      name = "packages/deployment-record/deployment_record.py";
      path = ../packages/deployment-record/deployment_record.py;
    }
    {
      name = "packages/deployment-record/prepare.py";
      path = ../packages/deployment-record/prepare.py;
    }
    {
      name = "packages/deployment-record/deployment-record.schema.json";
      path = ../lib/deployment-record.schema.json;
    }
    {
      name = "tests/deployment_prepare_test.py";
      path = ./deployment_prepare_test.py;
    }
  ];
  tools = pkgs.callPackage ../packages/deployment-record { };
in
assert lib.assertMsg (lib.all (passed: passed) (
  lib.attrValues cases
)) "Controlled deployment contracts failed";
pkgs.runCommand "controlled-deployment-tests"
  {
    nativeBuildInputs = [
      pkgs.gitMinimal
      (pkgs.python3.withPackages (p: [
        p.jsonschema
        p.rfc3339-validator
      ]))
    ];
    passthru = { inherit cases; };
  }
  ''
      test -e ${checks.deploy-schema}
      test -e ${checks.deploy-activate}
    ${tools}/bin/deployment-record --help >/dev/null
    export DEPLOYMENT_PREPARE_BINARY=${tools}/bin/deployment-prepare
      python3 -B ${source}/tests/deployment_prepare_test.py
    python3 -B ${./deployment_sentinel_test.py} \
      --activator ${node.profiles.system.path}/activate-rs \
      --temp-path ${lib.escapeShellArg node.tempPath}
      touch "$out"
  ''
