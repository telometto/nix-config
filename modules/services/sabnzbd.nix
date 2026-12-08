{
  lib,
  config,
  pkgs,
  ...
}:
let
  cfg = config.sys.services.sabnzbd;
  writablePaths = [ cfg.dataDir ] ++ cfg.sandbox.extraReadWritePaths;
  inherit (cfg) configFile;
  port = toString cfg.port;
  execStart = "${pkgs.sabnzbd}/bin/sabnzbd -f ${configFile} -s 0.0.0.0:${port}";
in
{
  options.sys.services.sabnzbd = {
    enable = lib.mkEnableOption "SABnzbd";

    sandbox = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Apply the tested downloader sandbox; disable only for a documented compatibility exception.";
      };
      extraReadWritePaths = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = "Existing absolute download/media/work directories in addition to dataDir; no directories are created.";
      };
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 8080;
      description = "Web UI port for SABnzbd.";
    };

    dataDir = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/sabnzbd";
      description = "State/config directory for SABnzbd.";
    };

    configFile = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/sabnzbd/sabnzbd.ini";
      description = "Path to SABnzbd config file.";
    };

    user = lib.mkOption {
      type = lib.types.str;
      default = "sabnzbd";
    };

    group = lib.mkOption {
      type = lib.types.str;
      default = "sabnzbd";
    };

    openFirewall = lib.mkOption {
      type = lib.types.bool;
      default = false;
    };
  };

  config = lib.mkIf cfg.enable {
    users.groups.${cfg.group} = { };

    users.users.${cfg.user} = {
      isSystemUser = true;
      inherit (cfg) group;
      home = cfg.dataDir;
    };

    systemd.tmpfiles.rules = [
      "d ${cfg.dataDir} 0750 ${cfg.user} ${cfg.group} -"
    ];

    systemd.services.sabnzbd = {
      description = "SABnzbd";
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      wantedBy = [ "multi-user.target" ];
      unitConfig.RequiresMountsFor = lib.mkIf cfg.sandbox.enable writablePaths;
      serviceConfig = {
        User = cfg.user;
        Group = "users";
        SupplementaryGroups = [ cfg.group ];
        ExecStart = execStart;
        Restart = "on-failure";
        UMask = "002";
      }
      // lib.optionalAttrs cfg.sandbox.enable (
        import ../../lib/downloader-service-sandbox.nix {
          inherit writablePaths;
        }
      );
    };

    networking.firewall = lib.mkIf cfg.openFirewall {
      allowedTCPPorts = [ cfg.port ];
    };
  };
}
