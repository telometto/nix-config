{
  lib,
  config,
  pkgs,
  ...
}:
let
  cfg = config.sys.programs.gaming;
  FONTS = with pkgs; [
    noto-fonts
    noto-fonts-cjk-sans
    noto-fonts-cjk-serif
    noto-fonts-color-emoji
  ];
in
{
  options.sys.programs.gaming = {
    enable = lib.mkEnableOption "Gaming stack (gamescope, steam, gamemode)";

    steam = {
      enable = lib.mkEnableOption "Enable Steam";

      openSteamLanPorts = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Open the firewall for Steam Local Network Game Transfers when Steam is enabled.";
      };
    };

    openWc3Ports = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Whether to forward Wc3 ports";
    };
  };

  config = lib.mkIf cfg.enable {
    hardware.steam-hardware.enable = lib.mkDefault true;

    fonts.packages = FONTS;

    programs = {
      gamescope = {
        enable = lib.mkDefault true;
        capSysNice = lib.mkDefault true;
      };

      steam = lib.mkIf cfg.steam.enable {
        enable = true;
        localNetworkGameTransfers.openFirewall = cfg.steam.openSteamLanPorts;
        extest.enable = lib.mkDefault true;
        protontricks.enable = lib.mkDefault true;
        gamescopeSession.enable = lib.mkForce true;
        extraPackages = with pkgs; [
          gamemode
          mangohud
          steam-run
          sc-controller # Replaced deprecated steamcontroller
          steamtinkerlaunch
          protonplus
        ];
        extraCompatPackages = with pkgs; [ proton-ge-bin ];
        fontPackages = FONTS;
      };
      gamemode.enable = lib.mkDefault true;

      appimage = {
        enable = lib.mkDefault true;
        binfmt = lib.mkDefault true;
      };
    };

    networking.firewall = lib.mkIf cfg.openWc3Ports rec {
      allowedTCPPortRanges = [
        {
          from = 6112;
          to = 6119;
        }
      ];
      allowedUDPPortRanges = allowedTCPPortRanges;
    };
  };
}
