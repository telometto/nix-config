# Pure public contracts: nix-instantiate --eval --strict --json tests/architecture-inventory.nix
let
  assemble = import ../lib/host-configurations.nix;
  mkHost = hostname: extraModules: { inherit hostname extraModules; };
  fixture = assemble {
    physicalHosts = [
      "build-node"
      "snowfall"
    ];
    inherit mkHost;
    microvmConfigurations."fixture-vm" = "unchanged guest";
  };
  accepted =
    physicalHosts:
    (builtins.tryEval (
      builtins.attrNames (assemble {
        inherit physicalHosts mkHost;
      })
    )).success;
  validateGuests = import ../vms/validate-vm-outputs.nix;
  guestRegistry = {
    alpha = { };
    flaresolverr = { };
  };
  guestOutputs.alpha-vm = "unchanged guest";
  acceptsGuests =
    registry: outputs:
    (builtins.tryEval (builtins.attrNames (validateGuests registry outputs))).success;
  consts = import ../lib/constants.nix;
  registry = import ../vms/vm-registry.nix { inherit consts; };
  productionGuests = import ../vms/flake-microvms.nix {
    inputs.nix-microvms.lib.mkMicrovm = arguments: arguments;
    system = "x86_64-linux";
    VARS = { };
    inherit consts;
  };
  publicFlake = (import ../flake.nix).outputs {
    self = { };
    nixpkgs.lib.nixosSystem = arguments: {
      fixtureHostname = arguments.specialArgs.hostname;
    };
    nix-microvms.lib.mkMicrovm = _arguments: { fixtureGuest = true; };
    nix-secrets.vars.varsFile = throw "Private inputs must stay unevaluated in inventory checks";
  };
  physicalNames = builtins.fromJSON (builtins.readFile ../lib/physical-hosts.json);
  cases = {
    rootFlakePackagesAssemble =
      builtins.all (name: builtins.hasAttr name publicFlake.packages.x86_64-linux)
        [
          "deployment-record"
          "security-log-archive"
        ];
    physicalAndGuestOutputs =
      builtins.attrNames fixture == [
        "build-node"
        "fixture-vm"
        "snowfall"
      ];
    hostConstructorReceivesName =
      fixture.build-node.hostname == "build-node" && fixture.snowfall.hostname == "snowfall";
    extraModulesRemainEmpty = fixture.build-node.extraModules == [ ];
    guestOutputPreserved = fixture.fixture-vm == "unchanged guest";
    validPhysicalInventory = accepted (
      builtins.fromJSON (builtins.readFile ../lib/physical-hosts.json)
    );
    rootFlakeUsesPhysicalInventory =
      builtins.all (name: publicFlake.nixosConfigurations.${name}.fixtureHostname == name) physicalNames
      &&
        builtins.length (builtins.attrNames publicFlake.nixosConfigurations)
        == builtins.length physicalNames + builtins.length (builtins.attrNames registry) - 1;
    acceptsDnsLengthBoundaries = accepted [
      "a"
      (builtins.concatStringsSep "" (builtins.genList (_: "a") 63))
    ];
    rejectsInvalidPhysicalInventory = builtins.all (hosts: !(accepted hosts)) [
      [ ]
      { }
      [
        "snowfall"
        "snowfall"
      ]
      [
        "snowfall"
        null
      ]
      [
        "snowfall"
        "../private"
      ]
      [
        "snowfall"
        "-leading"
      ]
      [
        "snowfall"
        "trailing-"
      ]
      [
        "snowfall"
        "two words"
      ]
      [
        "snowfall"
        "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      ]
    ];
    rejectsGuestCollision =
      !(builtins.tryEval (
        builtins.attrNames (assemble {
          physicalHosts = [ "fixture-vm" ];
          inherit mkHost;
          microvmConfigurations."fixture-vm" = "guest";
        })
      )).success;
    acceptsEmbeddedFlareSolverrReservation = acceptsGuests guestRegistry guestOutputs;
    preservesGuestValues = (validateGuests guestRegistry guestOutputs).alpha-vm == "unchanged guest";
    rejectsOrphanAllocation = !(acceptsGuests (guestRegistry // { orphan = { }; }) guestOutputs);
    rejectsMissingGuestOutput = !(acceptsGuests guestRegistry { });
    rejectsUnregisteredGuestOutput =
      !(acceptsGuests guestRegistry (guestOutputs // { unknown-vm = "unknown"; }));
    rejectsStandaloneFlareSolverr =
      !(acceptsGuests guestRegistry (guestOutputs // { flaresolverr-vm = "reserved"; }));
    requiresFlareSolverrReservation =
      !(acceptsGuests (builtins.removeAttrs guestRegistry [ "flaresolverr" ]) guestOutputs);
    productionGuestInventoryValid = acceptsGuests registry productionGuests;
    embeddedFlareSolverrUsesReservedPort =
      let
        prowlarr = import ../vms/prowlarr.nix { inherit consts; };
      in
      prowlarr.services.flaresolverr.enable
      && prowlarr.services.flaresolverr.port == registry.flaresolverr.port;
  };
  failures = builtins.filter (name: !cases.${name}) (builtins.attrNames cases);
in
assert
  failures == [ ]
  || throw "Architecture inventory contracts failed: ${builtins.concatStringsSep ", " failures}";
cases
