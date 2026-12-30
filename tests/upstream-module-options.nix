{ pkgs }:
let
  inherit (pkgs) lib;
  inherit (pkgs.stdenv.hostPlatform) system;
  fixturePkgs = import pkgs.path {
    inherit system;
    config.allowUnfreePredicate = pkg: lib.getName pkg == "nvidia-x11";
  };
  evaluate =
    settings:
    (import (pkgs.path + "/nixos/lib/eval-config.nix") {
      inherit system;
      pkgs = fixturePkgs;
      modules = [
        ../modules/boot/plymouth.nix
        ../modules/hardware/nvidia.nix
        ../modules/programs/gaming.nix
        ../modules/services/glance.nix
        ../modules/services/grafana.nix
        ../modules/services/prometheus-exporters.nix
        ../modules/services/traefik.nix
        { system.stateVersion = "26.11"; }
        settings
      ];
    }).config;
  gaming =
    settings:
    (evaluate {
      sys.programs.gaming = {
        enable = true;
      }
      // settings;
    }).networking.firewall;
  closed = gaming { steam.enable = true; };
  inactive = gaming { steam.openSteamLanPorts = true; };
  transfers = gaming {
    steam = {
      enable = true;
      openSteamLanPorts = true;
    };
  };
  wc3 = gaming { openWc3Ports = true; };
  noRanges = fw: fw.allowedTCPPortRanges == [ ] && fw.allowedUDPPortRanges == [ ];
  noPorts = fw: fw.allowedTCPPorts == [ ] && fw.allowedUDPPorts == [ ] && noRanges fw;
  desktop = evaluate {
    sys = {
      boot.plymouth.enable = true;
      hardware.nvidia = {
        enable = true;
        open = true;
      };
      services.prometheusExporters.nvidia = {
        enable = true;
        port = 19835;
        openFirewall = true;
      };
    };
  };
  exporter = desktop.services.prometheus.exporters.nvidia-gpu;
  dashboards =
    openFirewall:
    (evaluate {
      sys.services = {
        glance = {
          enable = true;
          inherit openFirewall;
          settings.server.port = 18080;
        };
        grafana = {
          enable = true;
          inherit openFirewall;
          extraSettings.server.http_port = 13000;
        };
      };
    }).networking.firewall;
in
assert noPorts closed && noPorts inactive;
assert transfers.allowedTCPPorts == [ 27040 ];
assert transfers.allowedUDPPorts == [ 27036 ];
assert noRanges transfers;
assert
  wc3.allowedTCPPortRanges == [
    {
      from = 6112;
      to = 6119;
    }
  ];
assert wc3.allowedUDPPortRanges == wc3.allowedTCPPortRanges;
assert lib.count (p: p == "splash") desktop.boot.kernelParams == 1;
assert desktop.hardware.nvidia.moduleParams.nvidia-drm.fbdev == 1;
assert !(lib.elem "nvidia-drm.fbdev=1" desktop.boot.kernelParams);
assert exporter.enable && exporter.openFirewall && exporter.port == 19835;
assert exporter.settings."web.listen-address" == ":19835";
assert desktop.systemd.services.prometheus-nvidia-gpu-exporter.serviceConfig.DynamicUser;
assert noPorts (dashboards false);
assert
  (dashboards true).allowedTCPPorts == [
    13000
    18080
  ];
pkgs.runCommand "upstream-module-options" { } "touch $out"
