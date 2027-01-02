{ consts, ... }:
let
  reg = (import ./vm-registry.nix { inherit consts; }).ombi;
in
{
  imports = [
    ./base.nix
    (import ./mkMicrovmConfig.nix reg)
  ];

  microvmServices.ombi.enable = true;
  microvmServices.volumes.ombi.image = "ombi-state.img";

  services.ombi = {
    inherit (reg) port;
    dataDir = "/var/lib/ombi";
    openFirewall = true;
  };

  systemd.tmpfiles.rules = [ "d /var/lib/ombi 0700 ombi ombi -" ];
}
