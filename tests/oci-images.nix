{ pkgs }:
let
  inherit (pkgs) lib;
  pins = import ../lib/oci-images.nix;
  pinned = value: builtins.match ".+@sha256:[0-9a-f]{64}" value != null;
  evaluate =
    name: settings:
    (lib.evalModules {
      specialArgs = {
        inherit pkgs;
        consts = import ../lib/constants.nix;
      };
      modules = [
        ../containers/${name}.nix
        ({ lib, ... }: {
          options = {
            assertions = lib.mkOption {
              type = lib.types.listOf lib.types.attrs;
              default = [ ];
            };
            home.homeDirectory = lib.mkOption {
              type = lib.types.str;
              default = "/synthetic-home";
            };
            systemd = lib.mkOption {
              type = lib.types.attrs;
              default = { };
            };
            virtualisation.quadlet.containers = lib.mkOption {
              type = lib.types.attrsOf lib.types.attrs;
              default = { };
            };
            virtualisation.quadlet.pods = lib.mkOption {
              type = lib.types.attrsOf lib.types.attrs;
              default = { };
            };
            sops = lib.mkOption {
              type = lib.types.attrs;
              default = { };
            };
          };
          config.services = settings;
        })
      ];
    }).config;
  imagesOf =
    cfg: map (c: c.containerConfig.image) (builtins.attrValues cfg.virtualisation.quadlet.containers);
  containerCases = [
    (evaluate "ollama" { ollama-container.enable = true; })
    (evaluate "ollama" {
      ollama-container = {
        enable = true;
        gpu.enable = true;
      };
    })
    (evaluate "subgen" { subgen-container.enable = true; })
    (evaluate "subgen" {
      subgen-container = {
        enable = true;
        gpu.enable = true;
      };
    })
    (evaluate "nominatim" { nominatim-container.enable = true; })
    (evaluate "immich-machine-learning" { immich-machine-learning-container.enable = true; })
    (evaluate "immich-machine-learning" {
      immich-machine-learning-container = {
        enable = true;
        acceleration = "cpu";
      };
    })
    (evaluate "subtitle-stack" {
      lingarr.enable = true;
      subgen.enable = true;
    })
  ];
  badOverride = evaluate "ollama" {
    ollama-container = {
      enable = true;
      image = "docker.io/ollama/ollama:latest";
    };
  };
  override = evaluate "ollama" {
    ollama-container = {
      enable = true;
      image = pins.ollama-rocm;
    };
  };
in
{
  defaults = builtins.all pinned (lib.concatMap imagesOf containerCases);
  immutableOverride = imagesOf override == [ pins.ollama-rocm ];
  mutableOverrideRejected =
    !(builtins.tryEval (builtins.deepSeq (imagesOf badOverride) true)).success;
}
