{ consts, ... }:
let
  flaresolverrPort = (import ./vm-registry.nix { inherit consts; }).flaresolverr.port;
in
{
  imports = [
    (import ./mkArrVm.nix {
      name = "prowlarr";
      media = false;
    })
  ];

  networking.firewall.allowedTCPPorts = [ flaresolverrPort ];

  # Prowlarr 3.2.1.5871 needs SDK 10.0.405. Keep its SDK and runtime
  # together until stable nixpkgs ships a compatible .NET package set.
  sys.overlays.fromInputs.nixpkgs-unstable = [ "dotnetCorePackages" ]; # TODO: Remove when stable provides SDK 10.0.405

  services.flaresolverr = {
    enable = true;
    port = flaresolverrPort;
  };

  sys.services.arrExporter.prowlarr.extraEnvironment.ENABLE_ADDITIONAL_METRICS = "true";
}
