{
  config,
  lib,
  pkgs,
  consts,
  ...
}:
let
  immichReg = (import ../../../vms/vm-registry.nix { inherit consts; }).immich;
  immichStorage = import ../../../vms/immich-storage.nix;
  immichBackupVolumes = immichStorage.backupVolumes;
  immichVmName = "${immichReg.name}-vm";
  immichVmEnabled = config.sys.virtualisation.microvm.instances.${immichReg.name}.enable or false;
  microvmStateDir = config.sys.virtualisation.microvm.stateDir;
  microvmStateDataset = lib.removePrefix "/" microvmStateDir;
  immichSnapshot = "${immichReg.name}-rsyncnet";
  immichBackupNames = map (volume: volume.name) immichBackupVolumes;
  immichBackupImages = map (volume: volume.image) immichBackupVolumes;

  matrixReg = (import ../../../vms/vm-registry.nix { inherit consts; })."matrix-synapse";
  matrixStorage = import ../../../vms/matrix-storage.nix;
  matrixBackupVolumes = matrixStorage.backupVolumes;
  matrixOptionalBackupVolumes = matrixStorage.optionalBackupVolumes;
  matrixVmName = "${matrixReg.name}-vm";
  matrixVmEnabled = config.sys.virtualisation.microvm.instances.${matrixReg.name}.enable or false;
  matrixSnapshot = "${matrixReg.name}-rsyncnet";
  matrixBackupNames = map (volume: volume.name) matrixBackupVolumes;
  matrixBackupImages = map (volume: volume.image) matrixBackupVolumes;
  matrixOptionalBackupNames = map (volume: volume.name) matrixOptionalBackupVolumes;
  matrixOptionalBackupImages = map (volume: volume.image) matrixOptionalBackupVolumes;
  matrixBackupPassphrase = config.sops.secrets."matrix-backup/borg-passphrase";
  matrixRsyncNetKey = "/root/.ssh/matrix-rsyncnet";
  matrixRsyncNetKnownHosts = "/root/.ssh/known_hosts-rsyncnet";

  pushoverEnabled = config.sys.services.grafanaPushover.enable or false;

  rsyncNetKey = "/root/.ssh/immich-rsyncnet";
  rsyncNetKnownHosts = "/root/.ssh/known_hosts-rsyncnet";

  curl = lib.getExe pkgs.curl;
in
{
  sops.secrets."matrix-backup/borg-passphrase" = lib.mkIf matrixVmEnabled {
    mode = "0400";
    owner = "root";
    group = "root";
  };

  assertions =
    lib.optionals immichVmEnabled [
      {
        assertion = lib.hasPrefix "/" microvmStateDir;
        message = "Immich backup requires sys.virtualisation.microvm.stateDir to be an absolute ZFS dataset mount path";
      }
      {
        assertion =
          immichBackupVolumes != [ ]
          && builtins.length (lib.unique immichBackupNames) == builtins.length immichBackupNames
          && builtins.length (lib.unique immichBackupImages) == builtins.length immichBackupImages;
        message = "vms/immich-storage.nix must define unique backup volume names and image files";
      }
      {
        assertion = lib.any (volume: volume.mountPoint == "/persist") immichBackupVolumes;
        message = "Immich backup storage contract must include the /persist volume";
      }
    ]
    ++ lib.optionals matrixVmEnabled [
      {
        assertion = lib.hasPrefix "/" microvmStateDir;
        message = "Matrix backup requires sys.virtualisation.microvm.stateDir to be an absolute ZFS dataset mount path";
      }
      {
        assertion =
          matrixBackupVolumes != [ ]
          && matrixOptionalBackupVolumes != [ ]
          &&
            builtins.length (lib.unique (matrixBackupNames ++ matrixOptionalBackupNames))
            == builtins.length (matrixBackupNames ++ matrixOptionalBackupNames)
          &&
            builtins.length (lib.unique (matrixBackupImages ++ matrixOptionalBackupImages))
            == builtins.length (matrixBackupImages ++ matrixOptionalBackupImages);
        message = "vms/matrix-storage.nix must define unique Matrix backup volume names and image files";
      }
      {
        assertion = lib.any (volume: volume.mountPoint == "/persist") matrixBackupVolumes;
        message = "Matrix backup storage contract must include the /persist volume";
      }
      {
        assertion = matrixBackupPassphrase.path != config.sys.secrets.borgKeyFile;
        message = "Matrix backup must use a passphrase separate from the Immich Borg backup";
      }
    ];

  sys.services.microvmBorgbackup = {
    enable = immichVmEnabled || matrixVmEnabled;
    jobs = {
      immich-rsyncnet = {
        enable = immichVmEnabled;
        vmName = immichVmName;
        stateDir = microvmStateDir;
        dataset = microvmStateDataset;
        snapshotName = immichSnapshot;
        requiredImages = immichBackupImages;
        repo = "ssh://zh6100@zh6100.rsync.net/./immich-borg";
        startAt = "03:30";
        archiveBaseName = "blizzard-immich";
        sshKeyFile = rsyncNetKey;
        knownHostsFile = rsyncNetKnownHosts;
        passphraseFile = config.sys.secrets.borgKeyFile;
        # Preserve the existing Immich credential check; Matrix is stricter.
        strictPassphrasePermissions = false;
        failureUnit = if pushoverEnabled then "immich-backup-failure-notify.service" else null;
      };
      matrix-rsyncnet = {
        enable = matrixVmEnabled;
        vmName = matrixVmName;
        stateDir = microvmStateDir;
        dataset = microvmStateDataset;
        snapshotName = matrixSnapshot;
        requiredImages = matrixBackupImages;
        optionalImages = matrixOptionalBackupImages;
        wholeDirectory = true;
        repo = "ssh://zh6100@zh6100.rsync.net/./matrix-borg";
        startAt = "04:30";
        archiveBaseName = "blizzard-matrix";
        sshKeyFile = matrixRsyncNetKey;
        knownHostsFile = matrixRsyncNetKnownHosts;
        passphraseFile = matrixBackupPassphrase.path;
        requiresSops = true;
        failureUnit = if pushoverEnabled then "matrix-backup-failure-notify.service" else null;
      };
    };
  };

  systemd.services = {
    immich-backup-failure-notify = lib.mkIf (pushoverEnabled && immichVmEnabled) {
      description = "Notify Pushover when the Immich backup fails";
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];
      script = ''
        ${curl} \
          --fail \
          --silent \
          --show-error \
          --max-time 30 \
          --retry 2 \
          --form "token=<${config.sys.secrets.pushoverApiTokenFile}" \
          --form "user=<${config.sys.secrets.pushoverUserKeyFile}" \
          --form-string "title=Immich backup failed" \
          --form-string "message=borgbackup-job-immich-rsyncnet.service failed on blizzard. Inspect its journal before the next scheduled run." \
          https://api.pushover.net/1/messages.json
      '';
      serviceConfig = {
        Type = "oneshot";
        User = "root";
        NoNewPrivileges = true;
        PrivateDevices = true;
        PrivateTmp = true;
        ProtectHome = true;
        ProtectSystem = "strict";
        ReadOnlyPaths = [
          config.sys.secrets.pushoverApiTokenFile
          config.sys.secrets.pushoverUserKeyFile
        ];
        RestrictAddressFamilies = [
          "AF_UNIX"
          "AF_INET"
          "AF_INET6"
        ];
        UMask = "0077";
      };
    };

    matrix-backup-failure-notify = lib.mkIf (pushoverEnabled && matrixVmEnabled) {
      description = "Notify Pushover when the Matrix backup fails";
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];
      script = ''
        ${curl} \
          --fail \
          --silent \
          --show-error \
          --max-time 30 \
          --retry 2 \
          --form "token=<${config.sys.secrets.pushoverApiTokenFile}" \
          --form "user=<${config.sys.secrets.pushoverUserKeyFile}" \
          --form-string "title=Matrix backup failed" \
          --form-string "message=borgbackup-job-matrix-rsyncnet.service failed on blizzard. Inspect its journal before the next scheduled run." \
          https://api.pushover.net/1/messages.json
      '';
      serviceConfig = {
        Type = "oneshot";
        User = "root";
        NoNewPrivileges = true;
        PrivateDevices = true;
        PrivateTmp = true;
        ProtectHome = true;
        ProtectSystem = "strict";
        ReadOnlyPaths = [
          config.sys.secrets.pushoverApiTokenFile
          config.sys.secrets.pushoverUserKeyFile
        ];
        RestrictAddressFamilies = [
          "AF_UNIX"
          "AF_INET"
          "AF_INET6"
        ];
        UMask = "0077";
      };
    };
  };
}
