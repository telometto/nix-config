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
  compiled = lib.mapAttrs (_: (import ../../lib/microvm-borg-job.nix { inherit lib pkgs; })) (
    lib.filterAttrs (_: job: job.enable) cfg.jobs
  );
in
{
  options.sys.services.microvmBorgbackup = {
    enable = lib.mkEnableOption "ZFS-snapshotted MicroVM Borg jobs";
    jobs = mkOption {
      default = { };
      description = "Independent MicroVM jobs; lifecycle hooks are generated from these facts.";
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
                description = "Job-owned snapshot name.";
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
    assertions = lib.mapAttrsToList (name: job: {
      assertion =
        job.requiredImages != [ ]
        &&
          builtins.length (lib.unique (job.requiredImages ++ job.optionalImages))
          == builtins.length (job.requiredImages ++ job.optionalImages);
      message = "MicroVM Borg job ${name} must declare nonempty, unique required/optional image names.";
    }) (lib.filterAttrs (_: job: job.enable) cfg.jobs);
    services.borgbackup.jobs = lib.mapAttrs (_: value: value.job) compiled;
    systemd.services = lib.mapAttrs' (
      name: value: lib.nameValuePair "borgbackup-job-${name}" value.service
    ) compiled;
  };
}
