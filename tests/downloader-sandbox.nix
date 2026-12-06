{
  pkgs,
  qbittorrentVm ? null,
  sabnzbdVm ? null,
}:
let
  inherit (pkgs) lib;
  fixturePkgs = import pkgs.path {
    system = pkgs.stdenv.hostPlatform.system;
    # The actual SABnzbd guest already permits its redistributable unrar.
    config.allowUnfreePredicate = pkg: lib.getName pkg == "unrar";
  };
  evaluate =
    enabled:
    (import (pkgs.path + "/nixos/lib/eval-config.nix") {
      pkgs = fixturePkgs;
      system = pkgs.stdenv.hostPlatform.system;
      specialArgs.consts = import ../lib/constants.nix;
      modules = [
        ../modules/services/qbittorrent.nix
        ../modules/services/sabnzbd.nix
        {
          sys.services = lib.genAttrs [ "qbittorrent" "sabnzbd" ] (_: {
            enable = true;
            sandbox = {
              enable = enabled;
              extraReadWritePaths = [ "/data" ];
            };
          });
        }
      ];
    }).config;
  cfg = evaluate true;
  off = evaluate false;
  hardened =
    unit:
    unit.NoNewPrivileges
    && unit.ProtectSystem == "strict"
    && unit.ProtectHome == "read-only"
    && unit.PrivateTmp
    && unit.PrivateDevices
    && unit.CapabilityBoundingSet == ""
    && unit.AmbientCapabilities == ""
    && unit.RestrictNamespaces
    && unit.RestrictSUIDSGID;
  units = name: cfg.systemd.services.${name}.serviceConfig;
  cases = {
    bothCustomUnitsHardened = lib.all (name: hardened (units name)) [
      "qbittorrent"
      "sabnzbd"
    ];
    explicitStateAndMedia =
      lib.all
        (
          name:
          (units name).ReadWritePaths == [
            "/var/lib/${name}"
            "/data"
          ]
        )
        [
          "qbittorrent"
          "sabnzbd"
        ];
    configuredMountsRequired =
      cfg.systemd.services.sabnzbd.unitConfig.RequiresMountsFor == [
        "/var/lib/sabnzbd"
        "/data"
      ];
    mediaGroupsAndModesPreserved =
      (units "sabnzbd").Group == "users"
      && (units "qbittorrent").SupplementaryGroups == [ "users" ]
      && (units "qbittorrent").UMask == "002"
      && (units "sabnzbd").UMask == "002";
    routingAndEnumerationPreserved =
      lib.elem "AF_INET" (units "qbittorrent").RestrictAddressFamilies
      && lib.elem "AF_INET6" (units "qbittorrent").RestrictAddressFamilies
      && lib.elem "AF_NETLINK" (units "qbittorrent").RestrictAddressFamilies
      && !((units "qbittorrent").PrivateNetwork or false);
    noPortOpenings =
      cfg.networking.firewall.allowedTCPPorts == [ ] && cfg.networking.firewall.allowedUDPPorts == [ ];
    documentedCompatibilityEscape =
      lib.all (name: !(off.systemd.services.${name}.serviceConfig ? ProtectSystem))
        [
          "qbittorrent"
          "sabnzbd"
        ];
    suppliedGuestContract =
      qbittorrentVm == null
      || (
        hardened qbittorrentVm.config.systemd.services.qbittorrent.serviceConfig
        && hardened sabnzbdVm.config.systemd.services.sabnzbd.serviceConfig
        && qbittorrentVm.config.systemd.services.qbittorrent.serviceConfig.Group == "users"
        && lib.elem "/data" qbittorrentVm.config.systemd.services.qbittorrent.serviceConfig.ReadWritePaths
        && lib.elem "/data" sabnzbdVm.config.systemd.services.sabnzbd.serviceConfig.ReadWritePaths
        &&
          lib.all
            (vm: lib.all (share: share.source != "/nix/store" || share.readOnly) vm.config.microvm.shares)
            [
              qbittorrentVm
              sabnzbdVm
            ]
      );
  };
in
assert lib.assertMsg (lib.all (value: value) (
  lib.attrValues cases
)) "Downloader sandbox contracts failed";
pkgs.runCommand "downloader-sandbox-tests" { passthru = { inherit cases; }; } ''touch "$out"''
