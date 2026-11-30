{
  name,
  media ? true,
}:
{ consts, lib, ... }:
let
  reg = (import ./vm-registry.nix { inherit consts; }).${name};
  spec = (import ../lib/arr-services.nix).${name};
  mediaStorage = import ./media-storage.nix;
  dataDir = "/var/lib/${name}";
in
{
  imports = [
    ./base.nix
    (import ./mkMicrovmConfig.nix (
      reg
      // {
        extraShares = lib.optional media mediaStorage.share;
      }
    ))
  ];

  microvmServices = {
    ${name}.enable = true;
    volumes.${name} = {
      image = "${name}-state.img";
      # This deployment uses static accounts, including Prowlarr. Preserve the
      # existing mount instead of selecting its DynamicUser backing path.
      mountPoint = dataDir;
    };
  };

  networking.firewall.allowedTCPPorts = [ reg.port ];
  systemd.tmpfiles.rules = lib.optional (name != "sonarr") "d ${dataDir} 0700 ${name} ${name} -";

  services.${name} = {
    inherit dataDir;
    openFirewall = false;
  }
  // lib.setAttrByPath (spec.portOption or [
    "settings"
    "server"
    "port"
  ]
  ) reg.port;

  # Keep the shared-media permissions used by the original guest service.
  systemd.services.${name}.serviceConfig = {
    DynamicUser = lib.mkForce false;
    SupplementaryGroups = [ "users" ];
    UMask = lib.mkForce "002";
  };

  sys.services.arrExporter.${name} = {
    enable = true;
    openFirewall = true;
    arrPort = reg.port;
  };
}
