{
  lib,
  config,
  pkgs,
  ...
}:
let
  cfg = config.sys.services.unpackerr;
in
{
  options.sys.services.unpackerr = {
    enable = lib.mkEnableOption "Unpackerr archive extraction";

    environmentFile = lib.mkOption {
      type = lib.types.str;
      default = "/etc/unpackerr/credentials.env";
      description = "Root-owned runtime environment file containing the Arr API keys. Never put credentials in Nix settings.";
    };

    downloadDir = lib.mkOption {
      type = lib.types.str;
      default = "/data/torrents";
      description = "Host download directory where Unpackerr may extract archives.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion =
          lib.hasPrefix "/" cfg.environmentFile && !lib.hasPrefix "/nix/store/" cfg.environmentFile;
        message = "Unpackerr credentials must use an absolute runtime path outside the Nix store.";
      }
    ];

    services.unpackerr = {
      enable = true;
      package = lib.mkDefault (pkgs.callPackage ../../packages/unpackerr { });
      group = "users";
      settings = {
        parallel = 1;
        file_mode = "0664";
        dir_mode = "0775";
        webserver = {
          metrics = false;
          listen_addr = "127.0.0.1:5656";
        };
      };
    };

    systemd.services.unpackerr = {
      # Provision credentials before the first start; do not run without keys.
      unitConfig = {
        ConditionPathExists = cfg.environmentFile;
        RequiresMountsFor = [ cfg.downloadDir ];
      };
      serviceConfig = {
        EnvironmentFile = [ cfg.environmentFile ];
        UMask = "0002";
        NoNewPrivileges = true;
        PrivateTmp = true;
        PrivateDevices = true;
        ProtectHome = true;
        ProtectSystem = "strict";
        ReadWritePaths = [ cfg.downloadDir ];
        RestrictSUIDSGID = true;
      };
    };
  };
}
