# This test imports only public nixpkgs and the pilot module, never the host flake.
{
  nixpkgs,
  system ? "x86_64-linux",
}:
let
  pkgs = import nixpkgs { inherit system; };
  inherit (pkgs) lib;
  make =
    enabled:
    import (nixpkgs + "/nixos/lib/eval-config.nix") {
      inherit system;
      modules = [
        ../modules/virtualisation/actual-pilot.nix
        {
          system.stateVersion = "26.05";
          networking.hostName = "blizzard";
          services.traefik.enable = true;
          systemd.services."microvm@production-probe".serviceConfig.ExecStart = "/production/runner";
          sys.virtualisation.actualPilot = lib.mkIf enabled {
            enable = true;
            nodeIP = "192.168.2.100";
          };
        }
      ];
    };
  off = (make false).config;
  on = (make true).config;
  pilotRules = on.sys.virtualisation.actualPilot.firewallRules;
  pilotConfig = on.environment.etc."k3s-actual-pilot/config.json";
  bootstrapService = on.systemd.services.actual-pilot-bootstrap;
  firewallService = on.systemd.services.actual-pilot-firewall;
  k3sService = on.systemd.services.k3s;
  settings = builtins.fromJSON (builtins.unsafeDiscardStringContext pilotConfig.text);
in
assert !off.services.k3s.enable;
assert !(off.systemd.services ? actual-pilot-bootstrap);
assert !(off.systemd.services ? actual-pilot-firewall);
assert on.services.k3s.enable;
# The pilot pins the k3s series. flake.lock selects the patch release.
assert on.services.k3s.package.outPath == pkgs.k3s_1_35.outPath;
assert settings."data-dir" == "/var/lib/rancher/k3s-actual-pilot";
assert settings."write-kubeconfig" == "/etc/rancher/k3s-actual-pilot/k3s.yaml";
assert settings."write-kubeconfig-mode" == "0600";
assert settings."cluster-cidr" == "10.44.0.0/16";
assert settings."service-cidr" == "10.45.0.0/16";
assert settings."cluster-dns" == "10.45.0.10";
assert settings."flannel-backend" == "vxlan";
assert settings."private-registry" == "/etc/k3s-actual-pilot/registries.json";
assert on.environment.etc."k3s-actual-pilot/registries.json".text == "{}";
assert
  settings."image-credential-provider-config" == "/etc/k3s-actual-pilot/no-credential-providers.yaml";
assert lib.hasPrefix "/nix/store/" settings."image-credential-provider-bin-dir";
assert !(on.environment.etc ? "k3s-actual-pilot/no-credential-providers.yaml");
assert !(settings."disable-kube-proxy" or false);
assert !(settings."disable-network-policy" or false);
assert lib.elem "traefik" on.services.k3s.disable;
assert lib.elem "servicelb" on.services.k3s.disable;
assert on.services.k3s.manifests == { };
assert on.services.k3s.containerdConfigTemplate == null;
assert (on.services.k3s.containerdConfigTemplateV3 or null) == null;
assert on.networking.firewall.enable;
assert on.networking.firewall.checkReversePath == off.networking.firewall.checkReversePath;
assert on.networking.firewall.trustedInterfaces == off.networking.firewall.trustedInterfaces;
assert on.networking.firewall.allowedTCPPorts == off.networking.firewall.allowedTCPPorts;
assert
  on.networking.firewall.interfaces.cni0.allowedTCPPorts == [
    6443
    10250
  ];
assert on.services.traefik.enable == off.services.traefik.enable;
assert
  on.systemd.services."microvm@production-probe".serviceConfig
  == off.systemd.services."microvm@production-probe".serviceConfig;
assert bootstrapService.environment.KUBECONFIG == settings."write-kubeconfig";
assert bootstrapService.serviceConfig.TimeoutStartSec != "infinity";
assert lib.elem "actual-pilot-firewall.service" k3sService.requires;
assert lib.elem "actual-pilot-firewall.service" k3sService.after;
assert lib.elem "firewall.service" firewallService.after;
assert lib.hasInfix "actual_pilot_preflight.py" k3sService.preStart;
assert k3sService.unitConfig.RequiresMountsFor == [ "/flash/enc/vms" ];
assert lib.hasInfix "priority -90" pilotRules;
assert lib.hasInfix "fib daddr type local" pilotRules;
assert !(firewallService.serviceConfig ? ExecStop);
{
  passed = true;
  checks = 41;
  configFile = pilotConfig.source;
  bootstrap = bootstrapService.serviceConfig.ExecStart;
  k3sExecStart = k3sService.serviceConfig.ExecStart;
  firewallRules = pkgs.writeText "actual-pilot-control-test.nft" pilotRules;
}
