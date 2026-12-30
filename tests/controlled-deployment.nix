{ pkgs, deployInput }:
let
  inherit (pkgs) lib;
  inherit (pkgs.stdenv.hostPlatform) system;
  deployLib = deployInput.lib.${system};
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
    inherit deployLib configuration;
    hostname = "192.0.2.1";
    sshUser = "fixture-admin";
  };
  node = declare arguments;
  checks = deployLib.deployChecks { nodes.fixture = node; };
  # Exercise the exported app and check without evaluating real hosts or running deploy-rs.
  revision = "1111111111111111111111111111111111111111";
  stub = pkgs.writeShellScriptBin "deploy" ''
    printf '%s\n' "$@" > invocation
  '';
  outputsFor =
    self:
    (import ../flake.nix).outputs {
      inherit self;
      nixpkgs = {
        inherit lib;
        legacyPackages.${system} = pkgs;
      };
      nix-secrets = throw "Deployment fixture evaluated private inputs";
      deploy-rs.packages.${system}.deploy-rs = stub;
      deploy-rs.lib.${system}.deployChecks = _: { deploy-activate = true; };
    };
  appFor = self: (outputsFor self).apps.${system}.deploy.program;
  app = appFor { rev = revision; };
  dirtyApp = appFor { dirtyRev = "${revision}-dirty"; };

  physicalHosts = builtins.fromJSON (builtins.readFile ../lib/physical-hosts.json);
  localBuilds = {
    distributedBuilds = false;
    buildMachines = [ ];
    sshServe.enable = false;
  };
  fleetCheck =
    overrides:
    (outputsFor {
      nixosConfigurations = lib.genAttrs physicalHosts (name: {
        config.nix = localBuilds // (overrides.${name} or { });
      });
    }).checks.${system}.deploy-activate;
  fleetCases = lib.mergeAttrsList (
    map (
      name:
      let
        rejects =
          settings:
          !(builtins.tryEval (fleetCheck {
            ${name} = settings;
          })).success;
      in
      {
        "${name}RejectsDistributedBuilds" = rejects { distributedBuilds = true; };
        "${name}RejectsBuildMachines" = rejects { buildMachines = [ { } ]; };
        "${name}RejectsSshServe" = rejects { sshServe.enable = true; };
      }
    ) physicalHosts
  );
  referenced = declare (arguments // { deployLib.activate.nixos = value: value; });
  runtime =
    (import (pkgs.path + "/nixos/lib/eval-config.nix") {
      inherit pkgs system;
      modules = [ ../hosts/blizzard/security/deployment.nix ];
    }).config;
  revisionFor =
    self:
    (import (pkgs.path + "/nixos/lib/eval-config.nix") {
      inherit pkgs system;
      specialArgs.inputs = { inherit self; };
      modules = [ ../modules/core/configuration-revision.nix ];
    }).config.system.configurationRevision;
  cases = fleetCases // {
    acceptsLocalBuilds = fleetCheck { };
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
    targetBuildAndPrivateState = node.remoteBuild && node.tempPath == "/run/deploy-rs";
    privateStateProvisioned = lib.elem "d ${node.tempPath} 0700 root root -" runtime.systemd.tmpfiles.rules;
    hostKeyAndAgent =
      lib.elem "StrictHostKeyChecking=yes" node.sshOpts && lib.elem "ForwardAgent=no" node.sshOpts;
    exactCleanRevision = revisionFor { rev = revision; } == revision;
    dirtyRevisionIsNotAccepted = revisionFor { dirtyRev = "1111111-dirty"; } == null;
  };
  failedCases = lib.attrNames (lib.filterAttrs (_: passed: !passed) cases);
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
assert lib.assertMsg (
  failedCases == [ ]
) "Controlled deployment contracts failed: ${lib.concatStringsSep ", " failedCases}";
pkgs.runCommand "controlled-deployment-tests"
  {
    nativeBuildInputs = with pkgs; [
      gitMinimal
      (python3.withPackages (
        p: with p; [
          jsonschema
          rfc3339-validator
        ]
      ))
    ];
    passthru = { inherit cases; };
  }
  ''
    test -e ${checks.deploy-schema}
    test -e ${checks.deploy-activate}

    expectRejection() {
      if "$@"; then
        echo "Unexpectedly accepted an unverified deployment" >&2
        exit 1
      fi
      test ! -e invocation
    }
    expectRejection ${app}
    expectRejection ${app} --checked-revision
    expectRejection ${app} --other ${revision}
    expectRejection ${app} --checked-revision 2222222222222222222222222222222222222222
    expectRejection ${dirtyApp} --checked-revision ${revision}
    expectRejection ${dirtyApp} --checked-revision ""
    expectRejection ${app} --checked-revision ${revision} .#other
    ${app} --checked-revision ${revision}
    printf '%s\n' --skip-checks 'git+file:.?rev=${revision}#blizzard' > expected
    diff -u expected invocation

    ${tools}/bin/deployment-record --help >/dev/null
    export DEPLOYMENT_PREPARE_BINARY=${tools}/bin/deployment-prepare
    python3 -B ${source}/tests/deployment_prepare_test.py
    python3 -B ${./deployment_sentinel_test.py} \
      --activator ${node.profiles.system.path}/activate-rs \
      --temp-path ${lib.escapeShellArg node.tempPath}
    touch "$out"
  ''
