# Explicit local source; deliberately does not import nix-config's private flake.
{ nixMicrovmsSource }:
let
  nixMicrovms = builtins.getFlake "path:${toString nixMicrovmsSource}";
in
import ./microvm-library.nix {
  inherit nixMicrovms;
  inputs = {
    inherit (nixMicrovms.inputs) nixpkgs microvm;
  };
}
