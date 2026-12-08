{ consts, ... }:
let
  reg = (import ./vm-registry.nix { inherit consts; }).tautulli;
in
{
  imports = [
    ./base.nix
    (import ./mkMicrovmConfig.nix reg)
  ];

  microvmServices.tautulli.enable = true;
  microvmServices.volumes.tautulli.image = "tautulli-state.img";
  networking.firewall.allowedTCPPorts = [ reg.port ];

  services.tautulli = {
    inherit (reg) port;
    dataDir = "/var/lib/tautulli";
    openFirewall = false;
  };

  systemd.tmpfiles.rules = [ "d /var/lib/tautulli 0700 plexpy nogroup -" ];
}
