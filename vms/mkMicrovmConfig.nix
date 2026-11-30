# Preserve the import-shaped deployment API while the public library is local.
# Passing nixMicrovms through specialArgs selects its reusable implementation;
# normal flake evaluation keeps the existing implementation until publication.
args:
moduleArgs@{ ... }:
let
  nixMicrovms = moduleArgs.nixMicrovms or null;
in
{
  imports = [
    (
      if nixMicrovms == null then
        import ./legacy-microvm-config.nix args
      else
        nixMicrovms.lib.mkMicrovmConfig (
          {
            networkDefaults = import ./microvm-network-defaults.nix;
            dns = "1.1.1.1";
          }
          // args
        )
    )
  ];
}
