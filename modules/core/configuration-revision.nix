{ lib, inputs, ... }:
{
  # A dirty checkout has no clean rev; never turn dirtyRev into accepted
  # deployment evidence. CI and the prepared receipt retain the exact SHA.
  system.configurationRevision = lib.mkDefault (inputs.self.rev or null);
}
