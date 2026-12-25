# Opt in from a host module. Keep the host's existing firewall backend.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.steam-sdr;
  playerDeclared = lib.any (user: user.name == cfg.player) (lib.attrValues config.users.users);
  source = ./steam-sdr.py;
  python = "${pkgs.python3}/bin/python3";
  client = pkgs.writeShellScriptBin "steam-sdr" ''
    export STEAM_SDR_RUNNER=${pkgs.systemd}/bin/systemd-run
    export STEAM_SDR_ALLOWED_POPS=${lib.escapeShellArg (lib.concatStringsSep " " cfg.allowedPops)}
    exec ${python} -I ${source} "$@"
  '';
in
{
  options.services.steam-sdr = {
    player = lib.mkOption {
      type = lib.types.nonEmptyStr;
      description = "Desktop account allowed to control Steam relay filtering.";
    };
    allowedPops = lib.mkOption {
      type = lib.types.nonEmptyListOf (lib.types.strMatching "[^[:space:]]+");
      default = [
        "lhr"
        "mad"
      ];
      example = [ "mad" ];
      description = "Steam relay point-of-presence codes the client keeps reachable.";
    };
  };

  config = {
    warnings = lib.optional (!playerDeclared) ''
      services.steam-sdr.player "${cfg.player}" is not declared in users.users.
      Check the spelling or ensure the external account exists before steam-sdr.socket starts.
    '';

    environment.systemPackages = [
      client
      pkgs.nftables
    ];

    programs.steam.extraPackages = [ client ];

    boot.kernelModules = [
      "nf_tables"
      "nft_socket"
    ];

    systemd.sockets.steam-sdr = {
      description = "Steam relay filter control socket";
      wantedBy = [ "sockets.target" ];
      socketConfig = {
        ListenStream = "/run/steam-sdr.sock";
        SocketUser = cfg.player;
        SocketMode = "0600";
        RemoveOnStop = true;
      };
    };

    systemd.services.steam-sdr = {
      description = "Manage per-game nftables sets for Steam relays";
      requires = [ "steam-sdr.socket" ];
      after = [ "steam-sdr.socket" ];
      serviceConfig = {
        ExecStart = "${python} -I ${source} _serve ${pkgs.nftables}/bin/nft";
        DynamicUser = true;
        AmbientCapabilities = [ "CAP_NET_ADMIN" ];
        CapabilityBoundingSet = [ "CAP_NET_ADMIN" ];
        NoNewPrivileges = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        ProtectControlGroups = true;
        ProtectKernelModules = true;
        ProtectKernelLogs = true;
        ProtectKernelTunables = true;
        PrivateDevices = true;
        MemoryDenyWriteExecute = true;
        RestrictAddressFamilies = [
          "AF_UNIX"
          "AF_NETLINK"
        ];
        RestrictNamespaces = true;
        LockPersonality = true;
        Restart = "on-failure";
        RestartSec = 2;
      };
    };
  };
}
