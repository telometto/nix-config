# Compile one facts-only MicroVM backup specification. The module owns policy;
# command injection is an internal seam for disposable external-action fixtures.
{
  lib,
  pkgs,
  commands ? {
    systemctl = lib.getExe' pkgs.systemd "systemctl";
    zfs = lib.getExe' pkgs.zfs "zfs";
    stat = lib.getExe' pkgs.coreutils "stat";
  },
}:
spec:
let
  inherit (commands) systemctl zfs stat;
  q = lib.escapeShellArg;
  unit = "microvm@${spec.vmName}.service";
  snapshotRef = "${spec.dataset}@${spec.snapshotName}";
  snapshotPath = "${spec.stateDir}/.zfs/snapshot/${spec.snapshotName}/${spec.vmName}";
  imagePaths = map (image: "${snapshotPath}/${image}") spec.requiredImages;
  optionalPaths = map (image: "${snapshotPath}/${image}") spec.optionalImages;
  credentials = [
    spec.sshKeyFile
    spec.knownHostsFile
    spec.passphraseFile
  ];
  protectedFiles = [
    spec.sshKeyFile
    spec.knownHostsFile
  ]
  ++ lib.optional spec.strictPassphrasePermissions spec.passphraseFile;
in
{
  job = {
    inherit (spec) repo startAt archiveBaseName;
    paths = if spec.wholeDirectory then [ snapshotPath ] else imagePaths;
    persistentTimer = true;
    doInit = false;
    compression = "zstd,3";
    wrapper = null;
    environment.BORG_RSH = "ssh -i ${lib.escapeShellArg spec.sshKeyFile} -o BatchMode=yes -o ConnectTimeout=30 -o IdentitiesOnly=yes -o ServerAliveInterval=10 -o ServerAliveCountMax=30 -o StrictHostKeyChecking=yes -o UserKnownHostsFile=${lib.escapeShellArg spec.knownHostsFile}";
    encryption = {
      mode = "repokey-blake2";
      passCommand = "cat ${lib.escapeShellArg spec.passphraseFile}";
    };
    extraArgs = [
      "--remote-path=borg14"
      "--lock-wait=600"
    ];
    extraCreateArgs = [ "--stats" ];
    preHook = ''
      set -euo pipefail
      microvmRestoreNeeded=0
      microvmSnapshotCreated=0
      microvmSnapshotAttempted=0
      # Convert catchable cancellation into EXIT so upstream's cleanup runs.
      trap 'exit 143' TERM
      trap 'exit 130' INT
      for requiredFile in ${lib.escapeShellArgs credentials}; do
        if [ ! -s "$requiredFile" ]; then
          echo "Required MicroVM backup credential is missing or empty: $requiredFile" >&2
          exit 1
        fi
      done
      for rootOwnedFile in ${lib.escapeShellArgs protectedFiles}; do
        if [ "$(${stat} --format='%U' "$rootOwnedFile")" != root ]; then
          echo "Backup credential must be root-owned: $rootOwnedFile" >&2
          exit 1
        fi
      done
      case "$(${stat} --format='%a' ${q spec.sshKeyFile})" in
        400|600) ;;
        *) echo "Backup SSH key must have mode 0400 or 0600" >&2; exit 1 ;;
      esac
      case "$(${stat} --format='%a' ${q spec.knownHostsFile})" in
        400|600|644) ;;
        *) echo "Backup known-hosts file has unsafe permissions" >&2; exit 1 ;;
      esac
      ${lib.optionalString spec.strictPassphrasePermissions ''
        if [ "$(${stat} --format='%a' ${q spec.passphraseFile})" != 400 ]; then
          echo "Backup passphrase must have mode 0400" >&2
          exit 1
        fi
      ''}
      if [ "$(${zfs} get -H -o value mountpoint ${q spec.dataset})" != ${q spec.stateDir} ]; then
        echo "Backup ZFS dataset does not have the declared state mountpoint" >&2
        exit 1
      fi
      if ! borgWrapper list "''${extraArgs[@]}" >/dev/null; then
        echo "Backup repository preflight failed; leaving the VM untouched" >&2
        exit 1
      fi
      if [ "$(${systemctl} show --property=ActiveState --value ${q unit})" != active ]; then
        echo "Refusing backup of an inactive MicroVM: ${unit}" >&2
        exit 1
      fi
      microvmRestoreNeeded=1
      ${systemctl} stop ${q unit}
      if ${zfs} list -H -t snapshot -o name ${q snapshotRef} >/dev/null 2>&1; then
        ${zfs} destroy ${q snapshotRef}
      fi
      # A completed foreground command can be followed by a pending TERM trap
      # before the next assignment. Claim this now-empty job name first.
      microvmSnapshotAttempted=1
      ${zfs} snapshot ${q snapshotRef}
      microvmSnapshotCreated=1
      for backupPath in ${lib.escapeShellArgs imagePaths}; do
        if [ ! -f "$backupPath" ]; then
          echo "Required image is missing from backup snapshot: $backupPath" >&2
          exit 1
        fi
      done
      ${lib.optionalString (optionalPaths != [ ]) ''
        for backupPath in ${lib.escapeShellArgs optionalPaths}; do
          if [ -e "$backupPath" ] && [ ! -f "$backupPath" ]; then
            echo "Optional backup image is not a regular file: $backupPath" >&2
            exit 1
          fi
        done
      ''}
      ${systemctl} start ${q unit}
      ${systemctl} is-active --quiet ${q unit}
      microvmRestoreNeeded=0
    '';
    postHook = ''
      set -euo pipefail
      cleanupFailed=0
      if [ "''${microvmRestoreNeeded:-0}" -eq 1 ]; then
        if ${systemctl} start ${q unit} && ${systemctl} is-active --quiet ${q unit}; then
          microvmRestoreNeeded=0
        else
          echo "Failed to restore ${unit}; manual intervention required" >&2
          cleanupFailed=1
        fi
      fi
      if [ "''${microvmSnapshotAttempted:-0}" -eq 1 ]; then
        if [ "''${microvmSnapshotCreated:-0}" -eq 1 ] || ${zfs} list -H -t snapshot -o name ${q snapshotRef} >/dev/null 2>&1; then
          if ${zfs} destroy ${q snapshotRef}; then
            microvmSnapshotCreated=0
            microvmSnapshotAttempted=0
          else
            echo "Failed to destroy ${snapshotRef}; manual cleanup required" >&2
            cleanupFailed=1
          fi
        elif [ "''${exitStatus:-1}" -eq 0 ]; then
          echo "Cannot confirm expected backup snapshot; manual inspection required" >&2
          cleanupFailed=1
        else
          echo "No snapshot confirmed after failed creation; inspect ${snapshotRef} before retry" >&2
        fi
      fi
      if [ "$cleanupFailed" -ne 0 ]; then exit 1; fi
    '';
  };
  service = {
    wants = [
      "network-online.target"
    ]
    ++ lib.optional spec.requiresSops "sops-install-secrets.service";
    requires = lib.optional spec.requiresSops "sops-install-secrets.service";
    after = [
      "network-online.target"
      "multi-user.target"
      unit
    ]
    ++ lib.optional spec.requiresSops "sops-install-secrets.service";
    unitConfig = lib.optionalAttrs (spec.failureUnit != null) { OnFailure = [ spec.failureUnit ]; };
    serviceConfig = {
      ProtectHome = "read-only";
      ReadOnlyPaths = map (file: "-${file}") protectedFiles;
    };
  };
}
