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
  evaluate =
    useLibrary: args:
    (inputs.nixpkgs.lib.nixosSystem {
      inherit system;
      specialArgs = lib.optionalAttrs useLibrary { inherit nixMicrovms; };
      modules = [
        inputs.microvm.nixosModules.microvm
        (import ../vms/mkMicrovmConfig.nix args)
        { system.stateVersion = "24.11"; }
      ];
    }).config;

  snapshot = cfg: {
    microvm = {
      inherit (cfg.microvm)
        hypervisor
        mem
        vcpu
        volumes
        shares
        ;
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
  compatible = args: snapshot (evaluate false args) == snapshot (evaluate true args);
  customized = evaluate true overrides;

  helperAssertions =
    useLibrary: args:
    let
      implementation =
        if useLibrary then
          nixMicrovms.lib.mkMicrovmConfig (
            {
              inherit networkDefaults;
              dns = "1.1.1.1";
            }
            // args
          )
        else
          import ../vms/legacy-microvm-config.nix args;
    in
    (implementation { inherit lib; }).assertions;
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
      original = helperAssertions false (fixture // change);
      extracted = helperAssertions true (fixture // change);
    in
    original == extracted && lib.any (check: !check.assertion) extracted;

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

  constructed = nixMicrovms.lib.mkMicrovm {
    inputs = publicInputs;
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
assert constructed.config.microvm.hypervisor == "cloud-hypervisor";
assert constructed.config.microvm.vsock.cid == fixture.cid;
assert constructed.config.networking.firewall.allowedTCPPorts == [ 18081 ];
assert
  constructed.config.environment.etc."public-fixture".text == "constructor arguments forwarded";
pkgs.runCommand "microvm-library-compatibility" { } ''
  touch "$out"
''
