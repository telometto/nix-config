{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.sys.hardware.yubikey;
  stateDir = "/var/lib/yubikey";
  settings = {
    authfile = "${stateDir}/u2f_keys";
    origin = "pam://${config.networking.hostName}";
    cue = true;
    userpresence = 1;
    userverification = 0;
  };
in
{
  options.sys.hardware.yubikey = {
    enable = lib.mkEnableOption "YubiKey management and smart-card access";
    sudo = lib.mkEnableOption "YubiKey PIN and touch as an alternative to the sudo password";
    kdeUnlock = lib.mkEnableOption "a separate touch-only YubiKey option on the KDE lock screen";
    readers = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Users whose unprivileged KDE screen locker may read the root-managed PAM mapping.";
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        # Includes pcscd and YubiKey udev rules.
        programs.yubikey-manager.enable = true;
      }
      (lib.mkIf (cfg.sudo || cfg.kdeUnlock) {
        # Only the selected services use the key. Global PAM U2F stays off.
        environment.systemPackages = [ pkgs.pam_u2f ];
        users.groups.yubikey-pam.members = cfg.readers;
        systemd.tmpfiles.rules = [ "d ${stateDir} 0750 root yubikey-pam - -" ];
      })
      (lib.mkIf cfg.sudo {
        security.pam = {
          u2f.settings = settings // {
            pinverification = 1;
          };
          services.sudo.u2f = {
            enable = true;
            control = "sufficient";
          };
        };
      })
      (lib.mkIf cfg.kdeUnlock {
        assertions = [
          {
            assertion = cfg.readers != [ ];
            message = "YubiKey KDE unlock requires at least one sys.hardware.yubikey.readers entry.";
          }
        ];
        # Plasma 6.8 has a dedicated authenticator. Keep its password service
        # (kde) and initial login (plasmalogin) completely independent.
        environment.etc."xdg/kscreenlockerrc".text = ''
          [Authenticators]
          Universal2Factor=true
        '';
        security.pam.services.kde-u2f = {
          useDefaultRules = false;
          rules.auth.u2f = {
            order = 100;
            control = "required";
            modulePath = "${pkgs.pam_u2f}/lib/security/pam_u2f.so";
            settings = settings // {
              pinverification = 0;
            };
          };
        };
      })
    ]
  );
}
