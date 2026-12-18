{
  lib,
  config,
  pkgs,
  ...
}:
let
  cfg = config.sys.boot.lanzaboote;
in
{
  options.sys.boot.lanzaboote.enable = lib.mkEnableOption "Secure Boot";

  config = lib.mkIf cfg.enable {
    boot = {
      loader.systemd-boot.enable = lib.mkForce false; # ensure disabled when lanzaboote is on

      lanzaboote = {
        enable = lib.mkDefault true;
        pkiBundle = lib.mkDefault "/var/lib/sbctl";
      };
    };

    environment.systemPackages = with pkgs; [ sbctl ];
  };
}
