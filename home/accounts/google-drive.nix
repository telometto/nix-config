{
  config,
  lib,
  ...
}:
let
  cfg = config.hm.accounts.googleDrive;
  sopsEnabled = config.hm.security.sops.enable;
  sopsTarget =
    if config.sops.gnupg.home != null then "graphical-session-pre.target" else "default.target";
in
{
  options.hm.accounts.googleDrive = {
    enable = lib.mkEnableOption "native KDE Google Drive access using a private OAuth provider";

    providerSopsSecret = lib.mkOption {
      type = lib.types.str;
      default = "accounts/google-drive/provider";
      description = ''
        SOPS key containing the complete Google provider XML, including your own
        Desktop OAuth client credentials. Generate it with scripts/google_drive_provider.py.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = config.hm.desktop.kde.enable;
        message = "hm.accounts.googleDrive requires hm.desktop.kde.enable = true.";
      }
      {
        assertion = sopsEnabled;
        message = "hm.accounts.googleDrive requires hm.security.sops.enable = true.";
      }
    ];

    # libaccounts-glib checks the user's unsuffixed provider directory before
    # the system KDE provider. SOPS supplies the XML without a plaintext store file.
    hm.security.sops.secrets = lib.mkIf sopsEnabled {
      ${cfg.providerSopsSecret} = {
        path = "${config.xdg.dataHome}/accounts/providers/google.provider";
        mode = "0400";
      };
    };

    systemd.user.services.sops-nix.Unit.Before = lib.mkIf sopsEnabled [ sopsTarget ];
  };
}
