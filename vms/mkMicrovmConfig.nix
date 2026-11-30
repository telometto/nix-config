# Keep registry/network policy local while the public library owns infrastructure.
args:
{ inputs, ... }:
{
  imports = [
    (inputs.nix-microvms.lib.mkMicrovmConfig (
      {
        networkDefaults = import ./microvm-network-defaults.nix;
        dns = "1.1.1.1";
      }
      // args
    ))
  ];
}
