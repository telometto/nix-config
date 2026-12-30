{
  lib,
  config,
  ...
}:
let
  cfg = config.sys.hardware.nvidia;
in
{
  options.sys.hardware.nvidia = {
    enable = lib.mkEnableOption "NVIDIA GPU support with proprietary drivers";

    package = lib.mkOption {
      type = lib.types.package;
      default = config.boot.kernelPackages.nvidiaPackages.latest;
      description = "NVIDIA driver package to use";
    };

    modesetting = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Enable modesetting (required for Wayland)";
    };

    powerManagement = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Enable experimental power management (may cause sleep/suspend issues)";
      };

      finegrained = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Enable fine-grained power management (Turing or newer)";
      };
    };

    open = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Use open-source NVIDIA kernel module (Turing or newer).
        Recommended for RTX 20 series and newer (Ampere, Ada, Hopper).
        Required for driver version 560+.
      '';
    };

    nvidiaSettings = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Enable nvidia-settings utility";
    };

    containerToolkit = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Enable NVIDIA Container Toolkit for Docker/Podman GPU support";
    };

    cudaSupport = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Enable CUDA support in nixpkgs";
    };

    fbdev = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Enable fbdev for nvidia-drm";
    };
  };

  config = lib.mkIf cfg.enable {
    hardware = {
      nvidia-container-toolkit.enable = lib.mkIf cfg.containerToolkit true;

      graphics = {
        enable = lib.mkDefault true;
        enable32Bit = lib.mkDefault true;
      };

      nvidia = {
        modesetting.enable = cfg.modesetting;
        # NixOS already sets this for modesetting on drivers from 545 onward.
        moduleParams.nvidia-drm.fbdev = lib.mkIf cfg.fbdev (lib.mkDefault 1);

        powerManagement = {
          inherit (cfg.powerManagement) enable finegrained;
        };

        inherit (cfg) open nvidiaSettings package;
      };
    };

    nixpkgs.config.cudaSupport = cfg.cudaSupport;

    services.xserver.videoDrivers = [ "nvidia" ];
  };
}
