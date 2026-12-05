{
  lib,
  config,
  pkgs,
  ...
}:
let
  cfg = config.sys.services.microvmBorgbackup;
  inherit (lib) mkOption types;
  string =
    description:
    mkOption {
      type = types.str;
      inherit description;
    };
  enabledJobs = lib.filterAttrs (_: job: job.enable) cfg.jobs;
  vmNames = map (job: job.vmName) (builtins.attrValues enabledJobs);
  snapshotRefs = map (job: "${job.dataset}@${job.snapshotName}") (builtins.attrValues enabledJobs);
  compiled = lib.mapAttrs (
    _: (import ../../lib/microvm-borg-job.nix { inherit lib pkgs; })
  ) enabledJobs;
in
{
  options.sys.services.microvmBorgbackup = {
    enable = lib.mkEnableOption "ZFS-snapshotted MicroVM Borg jobs";
    jobs = mkOption {
      default = { };
      description = "Independent MicroVM jobs, with at most one enabled job per VM; lifecycle hooks are generated from these facts.";
      type = types.attrsOf (
        types.submodule (
          { name, ... }: {
            options = {
              enable = mkOption {
                type = types.bool;
                default = true;
                description = "Enable this job.";
              };
              vmName = string "Exact MicroVM instance name including its -vm suffix.";
              stateDir = mkOption {
                type = types.strMatching "/.+";
                description = "ZFS mountpoint containing instance directories.";
              };
              dataset = string "Exact ZFS dataset; its mountpoint is verified before interruption.";
              snapshotName = mkOption {
                type = types.strMatching "[a-zA-Z0-9_-]+";
                default = name;
                description = "Snapshot name exclusively owned by this enabled job within its dataset.";
              };
              requiredImages = mkOption {
                type = types.listOf (types.strMatching "[a-zA-Z0-9_.-]+[.]img");
                description = "Required regular image files relative to the snapshot instance directory.";
              };
              optionalImages = mkOption {
                type = types.listOf (types.strMatching "[a-zA-Z0-9_.-]+[.]img");
                default = [ ];
                description = "Optional images, validated when present.";
              };
              wholeDirectory = mkOption {
                type = types.bool;
                default = false;
                description = "Archive the whole snapshot instance directory rather than selected required images.";
              };
              repo = string "Borg repository URL; provisioning and restrictions are separate operator gates.";
              startAt = string "Independent systemd calendar schedule.";
              archiveBaseName = string "Service-specific archive prefix.";
              passphraseFile = string "Runtime passphrase file path, never its contents.";
              sshKeyFile = string "Runtime SSH key file path, never its contents.";
              knownHostsFile = string "Pinned known-hosts file path.";
              strictPassphrasePermissions = mkOption {
                type = types.bool;
                default = true;
                description = "Require the passphrase to be root-owned with mode 0400.";
              };
              requiresSops = mkOption {
                type = types.bool;
                default = false;
                description = "Order after and require sops-install-secrets.service.";
              };
              failureUnit = mkOption {
                type = types.nullOr types.str;
                default = null;
                description = "Existing notification unit to trigger on failure.";
              };
            };
          }
        )
      );
    };
  };
  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = builtins.length (lib.unique vmNames) == builtins.length vmNames;
        message = "Enabled MicroVM Borg jobs must target distinct vmName values; overlapping lifecycles can snapshot a running VM.";
      }
      {
        assertion = builtins.length (lib.unique snapshotRefs) == builtins.length snapshotRefs;
        message = "Enabled MicroVM Borg jobs must own distinct (dataset, snapshotName) pairs; snapshot replacement and cleanup require exclusive ownership.";
      }
    ]
    ++ lib.mapAttrsToList (name: job: {
      assertion =
        job.requiredImages != [ ]
        &&
          builtins.length (lib.unique (job.requiredImages ++ job.optionalImages))
          == builtins.length (job.requiredImages ++ job.optionalImages);
      message = "MicroVM Borg job ${name} must declare nonempty, unique required/optional image names.";
    }) enabledJobs;
    services.borgbackup.jobs = lib.mapAttrs (_: value: value.job) compiled;
    systemd.services = lib.mapAttrs' (
      name: value: lib.nameValuePair "borgbackup-job-${name}" value.service
    ) compiled;
  };
}
