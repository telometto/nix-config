{ inputs, pkgs, ... }:
let
  rustdeskPkgs = inputs.nixpkgs-rustdesk.legacyPackages.${pkgs.stdenv.hostPlatform.system};
in
{
  sys.services.rustdeskUnattended = {
    enable = true;
    package = rustdeskPkgs.rustdesk-flutter-unattended-wayland;
  };
}
