{ pkgs }:
let
  pins = import ../lib/oci-images.nix;
  pinned = value: builtins.match (import ../lib/oci-image-reference.nix) value != null;
  cases = import ./oci-images.nix { inherit pkgs; };
  trigger =
    (import (pkgs.path + "/nixos/lib/eval-config.nix") {
      system = pkgs.stdenv.hostPlatform.system;
      modules = [
        ../modules/services/trigger.nix
        {
          system.stateVersion = "26.11";
          sys.services.trigger = {
            enable = true;
            port = 13000;
            appOrigin = "https://trigger.example.test";
            auth.allowAllEmails = true;
            secrets = builtins.listToAttrs (
              map
                (name: {
                  inherit name;
                  value = "/run/synthetic/${name}";
                })
                [
                  "sessionSecretFile"
                  "magicLinkSecretFile"
                  "encryptionKeyFile"
                  "managedWorkerSecretFile"
                  "registryPasswordFile"
                  "minioPasswordFile"
                  "postgresPasswordFile"
                  "clickhousePasswordFile"
                ]
            );
          };
        }
      ];
    }).config.system.build.triggerCompose;
  source = pkgs.linkFarm "deployment-provenance-source" [
    {
      name = "tests/deployment_record_test.py";
      path = ./deployment_record_test.py;
    }
    {
      name = "tests/oci-image-references.json";
      path = ./oci-image-references.json;
    }
    {
      name = "packages/deployment-record/deployment_record.py";
      path = ../packages/deployment-record/deployment_record.py;
    }
    {
      name = "packages/deployment-record/deployment-record.schema.json";
      path = ../lib/deployment-record.schema.json;
    }
    {
      name = "docs/examples/deployment-record.json";
      path = ../docs/examples/deployment-record.json;
    }
  ];
in
assert pkgs.lib.assertMsg (builtins.all pinned (
  builtins.attrValues pins
)) "All OCI defaults must be fully qualified and digest qualified";
assert pkgs.lib.assertMsg (builtins.all (passed: passed) (
  builtins.attrValues cases
)) "Container module image contracts failed";
pkgs.runCommand "deployment-provenance-tests"
  {
    nativeBuildInputs = [
      (pkgs.python3.withPackages (
        p: with p; [
          jsonschema
          rfc3339-validator
          pyyaml
        ]
      ))
    ];
  }
  ''
    python -B ${source}/tests/deployment_record_test.py
    python -B - ${trigger} ${source}/packages/deployment-record/deployment-record.schema.json <<'PY'
    import json, re, sys, yaml
    services = yaml.safe_load(open(sys.argv[1]))["services"]
    pattern = json.load(open(sys.argv[2]))["$defs"]["imageReference"]["pattern"]
    assert len(services) == 9, services.keys()
    for name, service in services.items():
        assert re.fullmatch(pattern, service["image"]), name
    PY
    touch "$out"
  ''
