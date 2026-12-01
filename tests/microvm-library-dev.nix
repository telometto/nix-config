# Explicit flake reference (git+file:// for a checkout).
# Deliberately does not import nix-config's private flake.
{ nixMicrovmsSource }:
let
  nixMicrovms = builtins.getFlake nixMicrovmsSource;
in
import ./microvm-library.nix {
  inherit nixMicrovms;
  inputs = {
    inherit (nixMicrovms.inputs) nixpkgs microvm;
  };
}
