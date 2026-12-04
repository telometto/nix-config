{ inputs, ... }:
{
  # Keep the native module and options, but scope the access-control repair to
  # Codex rather than changing the merger used by other Home Manager programs.
  disabledModules = [ "programs/codex" ];
  imports = [
    (
      {
        config,
        lib,
        pkgs,
        ...
      }:
      import "${inputs.hm-stable}/modules/programs/codex" {
        inherit config pkgs;
        lib = lib.extend (
          _: prev: {
            hm = prev.hm // {
              generators = prev.hm.generators // {
                inherit
                  (import ../../lib/codex-generators.nix {
                    lib = prev;
                    homeManager = inputs.hm-stable;
                  })
                  mkImpureConfigMerger
                  ;
              };
            };
          }
        );
      }
    )
  ];
}
