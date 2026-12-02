{ lib, consts, ... }:
let
  reg = (import ./vm-registry.nix { inherit consts; }).overseerr;
in
{
  imports = [
    ./base.nix
    (import ./mkMicrovmConfig.nix reg)
  ];

  networking.firewall.allowedTCPPorts = [ reg.port ];

  virtualisation.podman.enable = true; # TODO: temporary
  security.sudo.wheelNeedsPassword = lib.mkForce false; # TODO: temporary

  microvmServices = {
    seerr.enable = true;
    # Seerr uses the existing Overseerr disk and a static service account.
    volumes.seerr = {
      image = "overseerr-state.img";
      mountPoint = "/var/lib/overseerr";
    };
  };

  services.seerr = {
    inherit (reg) port;
    openFirewall = false;
  };

  services.seerr.configDir = "/var/lib/overseerr";

  users.groups.seerr = { };
  users.users.seerr = {
    isSystemUser = true;
    group = "seerr";
  };

  systemd.services.seerr.serviceConfig = {
    # The state volume is a mount point, so it must not be relocated into
    # /var/lib/private by DynamicUser. StateDirectory also fixes ownership of
    # the existing data before the unprivileged service starts.
    DynamicUser = lib.mkForce false;
    User = "seerr";
    Group = "seerr";
    StateDirectory = lib.mkForce "overseerr";
    StateDirectoryMode = "0700";
  };
}
