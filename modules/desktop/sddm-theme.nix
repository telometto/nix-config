{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.sys.desktop.sddmTheme;
  theme = pkgs.sddm-astronaut.override { embeddedTheme = "pixel_sakura"; };
in
{
  options.sys.desktop.sddmTheme.enable = lib.mkEnableOption "the Pixel Sakura SDDM theme";

  config = lib.mkMerge [
    { sys.desktop.sddmTheme.enable = lib.mkDefault config.services.displayManager.sddm.enable; }

    (lib.mkIf (cfg.enable && config.services.displayManager.sddm.enable) {
      services.displayManager.sddm = {
        theme = "sddm-astronaut-theme";
        extraPackages = with pkgs.kdePackages; [
          qtsvg
          qtmultimedia
          qtvirtualkeyboard
        ];
      };

      environment.systemPackages = [ theme ];
      fonts.packages = [ theme ];
    })
  ];
}
