{
  config,
  lib,
  ...
}:
let
  cfg = config.hm.accounts.googleDrive;
  sopsEnabled = config.hm.security.sops.enable;
  sopsUsesGpgHome = config.sops.gnupg.home != null;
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

    # Plasma can start before default.target finishes. Pull age decryption into
    # the graphical startup transaction too; upstream already does this for GPG.
    systemd.user.services.sops-nix = lib.mkIf sopsEnabled {
      Unit.Before = [
        "graphical-session-pre.target"
      ]
      ++ lib.optional (!sopsUsesGpgHome) "default.target";
      Install.WantedBy = lib.optional (!sopsUsesGpgHome) "graphical-session-pre.target";
    };
  };
}
