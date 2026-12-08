{ pkgs }:
let
  inherit (pkgs) lib;
  pins = import ../lib/oci-images.nix;
  pinned = value: builtins.match (import ../lib/oci-image-reference.nix) value != null;
  references = builtins.fromJSON (builtins.readFile ./oci-image-references.json);
  evaluateModule =
    module: settings:
    (lib.evalModules {
      specialArgs = {
        inherit pkgs;
        consts = import ../lib/constants.nix;
      };
      modules = [
        module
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
            system = lib.mkOption {
              type = lib.types.attrs;
              default = { };
            };
            networking = lib.mkOption {
              type = lib.types.attrs;
              default = { };
            };
            boot = lib.mkOption {
              type = lib.types.attrs;
              default = { };
            };
            virtualisation = {
              docker = lib.mkOption {
                type = lib.types.attrs;
                default = { };
              };
              quadlet = {
                containers = lib.mkOption {
                  type = lib.types.attrsOf lib.types.attrs;
                  default = { };
                };
                pods = lib.mkOption {
                  type = lib.types.attrsOf lib.types.attrs;
                  default = { };
                };
              };
            };
            sops = lib.mkOption {
              type = lib.types.attrs;
              default = { };
            };
          };
          config = settings;
        })
      ];
    }).config;
  evaluate = name: settings: evaluateModule ../containers/${name}.nix { services = settings; };
  evaluateService =
    name: settings:
    (evaluateModule ../modules/services/${name}.nix { sys.services.${name} = settings; })
    .sys.services.${name};
  imageConsumers =
    map
      (
        name: reference:
        (evaluate name {
          "${name}-container" = {
            enable = true;
            image = reference;
          };
        }).services."${name}-container".image
      )
      [
        "ollama"
        "subgen"
        "nominatim"
        "immich-machine-learning"
      ]
    ++ map (name: reference: (evaluateService name { image = reference; }).image) [
      "brave"
      "firefox"
    ]
    ++ [ (reference: (evaluateService "trigger" { images.redis = reference; }).images.redis) ];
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
  qualifiedOverridesAccepted = builtins.all (
    consumer: builtins.all (reference: consumer reference == reference) references.accepted
  ) imageConsumers;
  shortAndMalformedOverridesRejected = builtins.all (
    consumer:
    builtins.all (
      reference: !(builtins.tryEval (builtins.deepSeq (consumer reference) true)).success
    ) references.rejected
  ) imageConsumers;
}
