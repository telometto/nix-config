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

  services.actual = {
    openFirewall = true;
    settings = {
      inherit (reg) port;
      dataDir = "/var/lib/actual";
    };
  };
}
