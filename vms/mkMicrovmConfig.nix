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

  # Registry allocations are deployment policy, not library convenience defaults.
  # Retain their original priority when the library's guest baseline is imported.
  microvm = {
    inherit (args) mem;
    vcpu = args.vcpu or 1;
  };
}
