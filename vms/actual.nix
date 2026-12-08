{ consts, ... }:
let
  reg = (import ./vm-registry.nix { inherit consts; }).actual;
in
{
  imports = [
    ./base.nix
    (import ./mkMicrovmConfig.nix reg)
  ];

  microvmServices.actual.enable = true;
  microvmServices.volumes.actual.image = "actual-state.img";

  networking.firewall.allowedTCPPorts = [ reg.port ];
  services.actual.settings = {
    inherit (reg) port;
    dataDir = "/var/lib/actual";
  };
}
