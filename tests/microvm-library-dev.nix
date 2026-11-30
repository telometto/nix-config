# Evaluate only public locked inputs, without fetching/importing nix-secrets.
# For a checkout override, pass a git+file:// flake reference.
{
  nixMicrovmsSource ? null,
}:
let
  lock = builtins.fromJSON (builtins.readFile ../flake.lock);
  publicInput =
    name:
    let
      node = lock.nodes.${lock.nodes.root.inputs.${name}}.locked;
    in
    builtins.getFlake "github:${node.owner}/${node.repo}/${node.rev}";
  nixMicrovms =
    if nixMicrovmsSource == null then
      publicInput "nix-microvms"
    else
      builtins.getFlake nixMicrovmsSource;
in
import ./microvm-library.nix {
  inherit nixMicrovms;
  inputs = {
    nixpkgs = publicInput "nixpkgs";
    microvm = publicInput "microvm";
  };
}
