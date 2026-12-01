# Public-only compatibility contract. Import this file directly with public
# inputs; evaluating nix-config's root flake is unnecessary.
{
  inputs,
  nixMicrovms,
  system ? "x86_64-linux",
}:
let
  inherit (inputs.nixpkgs) lib;
  pkgs = inputs.nixpkgs.legacyPackages.${system};
  publicInputs = {
    inherit (inputs) nixpkgs microvm;
  };
  consts = import ../lib/constants.nix;
  registry = import ../vms/vm-registry.nix { inherit consts; };
  networkDefaults = import ../vms/microvm-network-defaults.nix;
  expectedNames = [
    "actual"
    "adguard"
    "bazarr"
    "brave"
    "cross-seed"
    "firefly"
    "firefly-importer"
    "firefox"
    "gitea"
    "immich"
    "jellyfin"
    "lidarr"
    "matrix-synapse"
    "mealie"
    "ombi"
    "overseerr"
    "paperless"
    "pocket-id"
    "prowlarr"
    "qbittorrent"
    "radarr"
    "readarr"
    "sabnzbd"
    "searx"
    "sonarr"
    "tautulli"
    "trigger"
    "wireguard"
  ];
  fixture = {
    name = "compatibility";
    tapId = "vm-compat"; # Keep the synthetic NIC within Linux's 15-character limit.
    cid = 300;
    mac = "02:00:00:00:03:00";
    ip = "10.100.0.200";
    mem = 768;
    port = 18080; # Registry metadata is accepted without becoming a helper option.
  };
  overrides = fixture // {
    name = "dedicated";
    ip = "192.0.2.2";
    gateway = "192.0.2.1";
    prefixLength = 30;
    hostBridge = "fixture-br0";
    dns = "192.0.2.1";
    vcpu = 2;
    tapId = "fixture-tap";
    volumes = [
      {
        image = "compatibility-state.img";
        mountPoint = "/var/lib/compatibility";
        size = 512;
        direct = false;
      }
    ];
    persistVolume = {
      image = "compatibility-persist.img";
      mountPoint = "/persist";
      size = 128;
    };
    extraShares = [
      {
        source = "/srv/fixture";
        mountPoint = "/fixture";
        proto = "virtiofs";
        tag = "fixture";
        readOnly = true;
      }
    ];
    extraRoutes = [
      {
        Gateway = "192.0.2.1";
        Destination = "198.51.100.0/24";
      }
    ];
  };

  # Both branches use the genuine upstream NixOS and MicroVM modules. The
  # default branch intentionally omits the new specialArg to cover old callers.
  evaluateWith =
    library: args:
    (inputs.nixpkgs.lib.nixosSystem {
      inherit system;
      specialArgs = lib.optionalAttrs (library != null) { nixMicrovms = library; };
      modules = [
        inputs.microvm.nixosModules.microvm
        (import ../vms/mkMicrovmConfig.nix args)
        { system.stateVersion = "24.11"; }
      ];
    }).config;
  evaluate = useLibrary: evaluateWith (if useLibrary then nixMicrovms else null);

  assertionsHold =
    label: cfg:
    let
      failures = map (check: check.message) (lib.filter (check: !check.assertion) cfg.assertions);
    in
    lib.assertMsg (failures == [ ]) "${label}: ${lib.concatStringsSep "; " failures}";

  # A visible result from the injected helper proves the production adapter
  # selected it and forwarded deployment defaults and an explicit DNS override.
  markedLibrary = nixMicrovms // {
    lib = nixMicrovms.lib // {
      mkMicrovmConfig = args: {
        imports = [ (nixMicrovms.lib.mkMicrovmConfig args) ];
        environment.etc."library-dispatch".text = builtins.toJSON {
          inherit (args) networkDefaults dns;
        };
      };
    };
  };
  markedDefault = evaluateWith markedLibrary fixture;
  markedOverride = evaluateWith markedLibrary overrides;
  dispatchMatches =
    cfg: dns:
    lib.assertMsg (
      (cfg.environment.etc."library-dispatch".text or null)
      == builtins.toJSON { inherit networkDefaults dns; }
    ) "deployment adapter did not forward defaults/DNS through the injected helper";

  isStoreShare = share: share.tag == "ro-store" && share.mountPoint == "/nix/.ro-store";
  readOnlyStore =
    cfg:
    let
      shares = lib.filter isStoreShare cfg.microvm.shares;
    in
    builtins.length shares == 1 && (builtins.head shares).readOnly;

  snapshot = cfg: {
    microvm = {
      inherit (cfg.microvm)
        hypervisor
        mem
        vcpu
        volumes
        ;
      # Only the library's explicit store-export hardening may differ. Keep
      # every field of additional shares, including readOnly, in the comparison.
      shares = map (
        share: if isStoreShare share then builtins.removeAttrs share [ "readOnly" ] else share
      ) cfg.microvm.shares;
      inherit (cfg.microvm.vsock) cid;
      interfaces = map (interface: {
        inherit (interface)
          type
          id
          mac
          bridge
          ;
      }) cfg.microvm.interfaces;
    };
    networking = {
      inherit (cfg.networking)
        hostName
        useDHCP
        useNetworkd
        ;
      inherit (cfg.networking.firewall) enable;
    };
    primaryLink = {
      inherit (cfg.systemd.network.links."10-microvm-primary") matchConfig linkConfig;
    };
    primaryNetwork = {
      inherit (cfg.systemd.network.networks."20-lan")
        matchConfig
        linkConfig
        networkConfig
        routes
        ;
    };
    dockerNetwork = {
      inherit (cfg.systemd.network.networks."99-docker-ignore") matchConfig linkConfig;
    };
    waitOnline = cfg.systemd.network.wait-online.enable;
  };
  compatible =
    args:
    let
      original = evaluate false args;
      extracted = evaluate true args;
    in
    assertionsHold "${args.name} (legacy)" original
    && assertionsHold "${args.name} (library)" extracted
    && lib.assertMsg (readOnlyStore extracted) "${args.name}: library store export must be read-only"
    && lib.assertMsg (
      snapshot original == snapshot extracted
    ) "${args.name}: legacy and library infrastructure differ";
  customized = evaluate true overrides;

  negativeCases = [
    { ip = "300.0.0.1"; }
    { gateway = "invalid"; }
    { prefixLength = 0; }
    { prefixLength = 32; }
    { prefixLength = "24"; }
    { ip = "10.100.0.0"; }
    { ip = "10.100.0.255"; }
    { gateway = "10.100.0.0"; }
    { gateway = "10.100.0.255"; }
    { gateway = fixture.ip; }
    { gateway = "192.0.2.1"; }
    {
      ip = "192.0.2.2";
      gateway = "192.0.2.1";
    }
  ];
  rejectCompatibly =
    change:
    let
      # Evaluate the adapter as a NixOS module, so imported or nested library
      # modules remain valid implementations. Only rejection matters, not the
      # order or wording of successful and failed assertion records.
      rejects =
        useLibrary: lib.any (check: !check.assertion) (evaluate useLibrary (fixture // change)).assertions;
    in
    lib.assertMsg (rejects false && rejects true) "both helpers must reject ${builtins.toJSON change}";

  # Record constructor calls without importing personal service modules, then
  # evaluate a separate real guest below. No upstream options are mocked.
  recordConstruction = arguments: arguments;
  legacyAssembled = import ../vms/flake-microvms.nix {
    inputs = publicInputs // {
      nixpkgs = inputs.nixpkgs // {
        lib = lib // {
          nixosSystem = recordConstruction;
        };
      };
    };
    inherit system consts;
    VARS = {
      fixture = "public-only";
    };
  };
  assembled = import ../vms/flake-microvms.nix {
    inputs = publicInputs;
    inherit system consts;
    VARS = {
      fixture = "public-only";
    };
    nixMicrovms = {
      lib = nixMicrovms.lib // {
        mkMicrovm = recordConstruction;
      };
    };
  };
  assemblyMatches =
    name:
    let
      call = assembled."${name}-vm";
      legacyCall = legacyAssembled."${name}-vm";
      serviceModules = lib.tail call.modules;
      expected = [ ../vms/${name}.nix ];
    in
    call.system == system
    && legacyCall.system == system
    && legacyCall.specialArgs.nixMicrovms == null
    && builtins.head legacyCall.modules == builtins.head call.modules
    && builtins.elemAt legacyCall.modules 1 == inputs.microvm.nixosModules.microvm
    && lib.drop 2 legacyCall.modules == serviceModules
    &&
      builtins.attrNames call.inputs == [
        "microvm"
        "nixpkgs"
      ]
    && call.specialArgs.VARS == { fixture = "public-only"; }
    && call.specialArgs.consts == consts
    && call.specialArgs.system == system
    && call.specialArgs.jellyfinSettings == import ../vms/jellyfin-settings.nix
    && builtins.isFunction call.specialArgs.nixMicrovms.lib.mkMicrovm
    && builtins.head serviceModules == builtins.head expected
    && (
      if name == "matrix-synapse" then
        builtins.length serviceModules == 2
        && (builtins.elemAt serviceModules 1).services.mautrix-whatsapp.enable
      else
        builtins.length serviceModules == 1
    );

  # Distinguishable caller dependencies expose a constructor that silently
  # substitutes its own Nixpkgs or MicroVM input. Both still use real modules.
  constructorInputs = publicInputs // {
    nixpkgs = publicInputs.nixpkgs // {
      lib = lib // {
        nixosSystem =
          args:
          inputs.nixpkgs.lib.nixosSystem (
            args
            // {
              modules = args.modules ++ [
                { environment.etc."caller-nixpkgs".text = "consumer Nixpkgs selected"; }
              ];
            }
          );
      };
    };
    microvm = publicInputs.microvm // {
      nixosModules = publicInputs.microvm.nixosModules // {
        microvm = {
          imports = [ inputs.microvm.nixosModules.microvm ];
          environment.etc."caller-microvm".text = "consumer MicroVM selected";
        };
      };
    };
  };
  constructed = nixMicrovms.lib.mkMicrovm {
    inputs = constructorInputs;
    inherit system;
    specialArgs = {
      inherit nixMicrovms;
      fixturePort = 18081;
    };
    modules = [
      (import ../vms/mkMicrovmConfig.nix fixture)
      (
        { fixturePort, inputs, ... }:
        {
          system.stateVersion = "24.11";
          networking.firewall.allowedTCPPorts = [ fixturePort ];
          environment.etc."public-fixture".text =
            assert inputs ? microvm;
            "constructor arguments forwarded";
        }
      )
    ];
  };
in
assert
  builtins.attrNames assembled == lib.sort builtins.lessThan (map (name: "${name}-vm") expectedNames);
assert lib.all assemblyMatches expectedNames;
assert assertionsHold "marked default" markedDefault;
assert assertionsHold "marked override" markedOverride;
assert dispatchMatches markedDefault "1.1.1.1";
assert dispatchMatches markedOverride "192.0.2.1";
assert assertionsHold "constructed guest" constructed.config;
assert lib.assertMsg (
  (constructed.config.environment.etc."caller-nixpkgs".text or null) == "consumer Nixpkgs selected"
) "constructor ignored the caller's Nixpkgs input";
assert lib.assertMsg (
  (constructed.config.environment.etc."caller-microvm".text or null) == "consumer MicroVM selected"
) "constructor ignored the caller's MicroVM input";
assert constructed.config.microvm.hypervisor == "cloud-hypervisor";
assert constructed.config.microvm.vsock.cid == fixture.cid;
assert constructed.config.networking.firewall.allowedTCPPorts == [ 18081 ];
assert
  constructed.config.environment.etc."public-fixture".text == "constructor arguments forwarded";
assert lib.all (name: compatible registry.${name}) expectedNames;
assert compatible overrides;
assert lib.all rejectCompatibly negativeCases;
assert customized.microvm.mem == 768;
assert customized.microvm.vcpu == 2;
assert (builtins.head customized.microvm.interfaces).type == "tap";
assert (builtins.head customized.microvm.interfaces).id == "fixture-tap";
assert (builtins.head customized.microvm.interfaces).mac == fixture.mac;
assert
  map (volume: volume.image) customized.microvm.volumes == [
    "compatibility-state.img"
    "compatibility-persist.img"
  ];
assert customized.systemd.network.links."10-microvm-primary".linkConfig.Name == "microvm0";
assert customized.systemd.network.networks."20-lan".networkConfig.Address == [ "192.0.2.2/30" ];
assert customized.systemd.network.networks."20-lan".networkConfig.Gateway == "192.0.2.1";
pkgs.runCommand "microvm-library-compatibility" { } ''
  touch "$out"
''
