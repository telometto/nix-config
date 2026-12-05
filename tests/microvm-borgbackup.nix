{ pkgs }:
let
  inherit (pkgs) lib;
  eval =
    modules:
    (import (pkgs.path + "/nixos/lib/eval-config.nix") {
      inherit pkgs;
      system = pkgs.stdenv.hostPlatform.system;
      inherit modules;
    }).config;
  host =
    enabled:
    eval [
      ../modules/services/microvm-borgbackup.nix
      ../hosts/blizzard/services/backup.nix
      ({ lib, ... }: {
        config._module.args.consts = import ../lib/constants.nix;
        options = {
          sys = {
            virtualisation.microvm.stateDir = lib.mkOption {
              type = lib.types.str;
              default = "/flash/enc/vms";
            };
            virtualisation.microvm.instances = lib.mkOption {
              type = lib.types.attrs;
              default = {
                immich.enable = enabled;
                matrix-synapse.enable = enabled;
              };
            };
            secrets.borgKeyFile = lib.mkOption {
              type = lib.types.str;
              default = "/run/synthetic/immich-passphrase";
            };
          };
          sops.secrets = lib.mkOption {
            default = { };
            type = lib.types.attrsOf (
              lib.types.submodule (
                { name, ... }: {
                  options = {
                    path = lib.mkOption {
                      type = lib.types.str;
                      default = "/run/synthetic/${name}";
                    };
                    mode = lib.mkOption {
                      type = lib.types.str;
                      default = "0400";
                    };
                    owner = lib.mkOption {
                      type = lib.types.str;
                      default = "root";
                    };
                    group = lib.mkOption {
                      type = lib.types.str;
                      default = "root";
                    };
                  };
                }
              )
            );
          };
        };
        config.system.stateVersion = "26.11";
      })
    ];
  enabledHost = host true;
  disabledHost = host false;
  immich = enabledHost.services.borgbackup.jobs.immich-rsyncnet;
  matrix = enabledHost.services.borgbackup.jobs.matrix-rsyncnet;
  matrixUnit = enabledHost.systemd.services.borgbackup-job-matrix-rsyncnet;
  fakeBin = pkgs.symlinkJoin {
    name = "microvm-borg-external-fixtures";
    paths =
      map
        (
          name:
          pkgs.writeShellScriptBin name ''
            exec ${lib.getExe pkgs.python3} ${./microvm_borg_runtime.py} ${name} "$@"
          ''
        )
        [
          "systemctl"
          "zfs"
          "stat"
          "borg"
        ];
  };
  compile = import ../lib/microvm-borg-job.nix {
    inherit lib pkgs;
    commands = {
      systemctl = "${fakeBin}/bin/systemctl";
      zfs = "${fakeBin}/bin/zfs";
      stat = "${fakeBin}/bin/stat";
    };
  };
  runner =
    wholeDirectory:
    let
      inherit
        (
          (compile {
            inherit wholeDirectory;
            vmName = "guest-vm";
            stateDir = "/build/microvm-borg-fixture/state";
            dataset = "fixture/state";
            snapshotName = "fixture";
            requiredImages = [
              "app.img"
              "db.img"
              "persist.img"
            ];
            optionalImages = [ "bridge.img" ];
            repo = "/build/microvm-borg-fixture/repository";
            startAt = "03:30";
            archiveBaseName = "synthetic";
            sshKeyFile = "/build/microvm-borg-fixture/credentials/key";
            knownHostsFile = "/build/microvm-borg-fixture/credentials/known-hosts";
            passphraseFile = "/build/microvm-borg-fixture/credentials/passphrase";
            strictPassphrasePermissions = true;
            requiresSops = false;
            failureUnit = null;
          })
        )
        job
        ;
      config = eval [
        {
          services.borgbackup.jobs.fixture = job // {
            inhibitsSleep = false;
          };
          system.stateVersion = "26.11";
        }
      ];
    in
    pkgs.writeShellScript "microvm-borg-upstream-runner" config.systemd.services.borgbackup-job-fixture.script;
in
assert
  immich.paths == map (name: "/flash/enc/vms/.zfs/snapshot/immich-rsyncnet/immich-vm/${name}") [
    "immich-state.img"
    "postgresql-state.img"
    "persist.img"
  ];
assert matrix.paths == [ "/flash/enc/vms/.zfs/snapshot/matrix-synapse-rsyncnet/matrix-synapse-vm" ];
assert immich.startAt == "03:30" && matrix.startAt == "04:30";
assert immich.repo == "ssh://zh6100@zh6100.rsync.net/./immich-borg";
assert matrix.repo == "ssh://zh6100@zh6100.rsync.net/./matrix-borg";
assert immich.encryption.passCommand != matrix.encryption.passCommand;
assert immich.environment.BORG_RSH != matrix.environment.BORG_RSH;
assert lib.hasInfix "-i /root/.ssh/immich-rsyncnet" immich.environment.BORG_RSH;
assert lib.hasInfix "-i /root/.ssh/matrix-rsyncnet" matrix.environment.BORG_RSH;
assert !immich.doInit && !matrix.doInit && immich.prune.keep == { } && matrix.prune.keep == { };
assert lib.elem "sops-install-secrets.service" matrixUnit.requires;
assert lib.elem "microvm@matrix-synapse-vm.service" matrixUnit.after;
assert !(lib.elem "microvm@matrix-synapse-vm.service" (matrixUnit.wants ++ matrixUnit.requires));
assert disabledHost.services.borgbackup.jobs == { };
pkgs.runCommand "microvm-borgbackup-tests" { nativeBuildInputs = [ pkgs.python3 ]; } ''
  export MICROVM_BORG_SELECTED=${runner false}
  export MICROVM_BORG_WHOLE=${runner true}
  export PATH=${fakeBin}/bin:${lib.makeBinPath [ pkgs.coreutils ]}:$PATH
  python -B ${./microvm_borg_runtime.py}
  touch "$out"
''
