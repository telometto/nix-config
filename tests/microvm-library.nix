# Real public-only deployment contracts; this file never imports private inputs.
{
  inputs,
  nixMicrovms ? inputs.nix-microvms,
  system ? "x86_64-linux",
}:
let
  inherit (inputs.nixpkgs) lib;
  pkgs = inputs.nixpkgs.legacyPackages.${system};
  publicInputs = {
    inherit (inputs) nixpkgs microvm;
    nix-microvms = nixMicrovms;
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
    port = 18080;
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
  evaluateWith =
    library: args:
    (library.lib.mkMicrovm {
      inputs = publicInputs // {
        nix-microvms = library;
      };
      inherit system;
      modules = [
        (import ../vms/mkMicrovmConfig.nix args)
        { system.stateVersion = "24.11"; }
      ];
    }).config;
  evaluate = evaluateWith nixMicrovms;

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

  readOnlyStore =
    cfg:
    let
      shares = lib.filter (
        share: share.tag == "ro-store" && share.mountPoint == "/nix/.ro-store"
      ) cfg.microvm.shares;
    in
    builtins.length shares == 1 && (builtins.head shares).readOnly;

  registryMatches =
    name:
    let
      reg = registry.${name};
      cfg = evaluate reg;
      nic = builtins.head cfg.microvm.interfaces;
      net = cfg.systemd.network.networks."20-lan";
    in
    assertionsHold "${name} (registry)" cfg
    && cfg.microvm.hypervisor == "cloud-hypervisor"
    && cfg.microvm.vsock.cid == reg.cid
    && cfg.microvm.mem == reg.mem
    && cfg.microvm.vcpu == (reg.vcpu or 1)
    && cfg.networking.hostName == "${reg.name}-vm"
    && !cfg.networking.useDHCP
    && cfg.networking.useNetworkd
    && cfg.networking.firewall.enable
    && builtins.length cfg.microvm.interfaces == 1
    && nic.type == "tap"
    && nic.id == (reg.tapId or "vm-${reg.name}")
    && nic.mac == reg.mac
    && cfg.systemd.network.links."10-microvm-primary".linkConfig.Name == "microvm0"
    && net.matchConfig.MACAddress == reg.mac
    && net.networkConfig.Address == [ "${reg.ip}/${toString (reg.prefixLength or 24)}" ]
    && net.networkConfig.Gateway == (reg.gateway or "10.100.0.1")
    && net.networkConfig.DNS == [ (reg.dns or "1.1.1.1") ]
    && net.linkConfig.RequiredForOnline == "routable"
    && cfg.systemd.network.wait-online.enable
    && cfg.systemd.network.networks."99-docker-ignore".linkConfig.Unmanaged
    &&
      map (v: { inherit (v) image mountPoint size; }) cfg.microvm.volumes == [
        {
          image = "persist.img";
          mountPoint = "/persist";
          size = 64;
        }
      ]
    &&
      map (s: {
        inherit (s)
          source
          mountPoint
          tag
          proto
          readOnly
          ;
      }) cfg.microvm.shares == [
        {
          source = "/nix/store";
          mountPoint = "/nix/.ro-store";
          tag = "ro-store";
          proto = "virtiofs";
          readOnly = true;
        }
      ];
  customized = evaluate overrides;
  vpn = evaluate (registry.qbittorrent // { extraRoutes = networkDefaults.vpnReturnRoutes; });
  helperAssertions =
    args:
    # Evaluate the adapter as a module, including assertions from nested imports.
    # Ignore unrelated options so malformed network inputs remain inspectable.
    (lib.evalModules {
      specialArgs.inputs = publicInputs;
      modules = [
        {
          config._module.check = false;
          options.assertions = lib.mkOption {
            type = lib.types.listOf lib.types.unspecified;
            default = [ ];
          };
        }
        (import ../vms/mkMicrovmConfig.nix args)
      ];
    }).config.assertions;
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
  # The library constructor is the boundary under test. Record its arguments to
  # verify that callers need only the normal flake inputs, with no opt-in arg.
  assembled = import ../vms/flake-microvms.nix {
    inputs = publicInputs // {
      nix-microvms = nixMicrovms // {
        lib = nixMicrovms.lib // {
          mkMicrovm = arguments: arguments;
        };
      };
    };
    inherit system consts;
    VARS.fixture = "public-only";
  };
  assemblyMatches =
    name:
    let
      call = assembled."${name}-vm";
      serviceModules = lib.tail call.modules;
    in
    call ? system
    && call.system == system
    && call.specialArgs.VARS == { fixture = "public-only"; }
    && call.specialArgs.consts == consts
    && call.specialArgs.jellyfinSettings == import ../vms/jellyfin-settings.nix
    && builtins.head serviceModules == ../vms/${name}.nix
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
  guestCases = import ./microvm-guest-profiles.nix {
    inputs = publicInputs;
    inherit system;
  };
in
assert assertionsHold "marked default" markedDefault;
assert assertionsHold "marked override" markedOverride;
assert dispatchMatches markedDefault "1.1.1.1";
assert dispatchMatches markedOverride "192.0.2.1";
assert lib.assertMsg (
  readOnlyStore markedDefault && readOnlyStore markedOverride
) "library store export must be read-only";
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
assert assertionsHold "customized guest" customized;
assert assertionsHold "VPN guest" vpn;
assert lib.assertMsg guestCases.usesLibraryProfiles
  "Deployment guests must use the compatible library profiles";
assert lib.assertMsg (lib.all (name: guestCases.${name}) (builtins.attrNames guestCases))
  "Guest profile contracts failed: ${
    builtins.concatStringsSep ", " (
      builtins.filter (name: !guestCases.${name}) (builtins.attrNames guestCases)
    )
  }";
assert lib.assertMsg (lib.all assemblyMatches expectedNames)
  "All guest outputs must use the library constructor without an opt-in argument";
assert
  builtins.attrNames assembled == lib.sort builtins.lessThan (map (name: "${name}-vm") expectedNames);
assert lib.assertMsg (lib.all registryMatches expectedNames)
  "Registry identities, state and network policy must be preserved";
assert lib.all (
  change:
  lib.assertMsg (lib.any (check: !check.assertion) (
    helperAssertions (fixture // change)
  )) "library must reject ${builtins.toJSON change}"
) negativeCases;
assert lib.all (check: check.assertion) (helperAssertions overrides);
assert customized.microvm.mem == 768 && customized.microvm.vcpu == 2;
assert (builtins.head customized.microvm.interfaces).id == "fixture-tap";
assert
  map (v: { inherit (v) image mountPoint size; }) customized.microvm.volumes == [
    {
      image = "compatibility-state.img";
      mountPoint = "/var/lib/compatibility";
      size = 512;
    }
    {
      image = "compatibility-persist.img";
      mountPoint = "/persist";
      size = 128;
    }
  ];
assert
  map (share: {
    inherit (share)
      source
      mountPoint
      tag
      proto
      readOnly
      ;
  }) customized.microvm.shares == [
    {
      source = "/nix/store";
      mountPoint = "/nix/.ro-store";
      tag = "ro-store";
      proto = "virtiofs";
      readOnly = true;
    }
  ]
  ++ overrides.extraShares;
assert (builtins.head customized.microvm.volumes).direct == false;
assert customized.systemd.network.networks."20-lan".networkConfig.Address == [ "192.0.2.2/30" ];
assert customized.systemd.network.networks."20-lan".networkConfig.Gateway == "192.0.2.1";
assert customized.systemd.network.networks."20-lan".routes == overrides.extraRoutes;
assert vpn.systemd.network.networks."20-lan".networkConfig.Gateway == "10.100.0.11";
assert
  vpn.systemd.network.networks."20-lan".routes == [
    {
      Gateway = "10.100.0.1";
      Destination = "192.168.0.0/16";
    }
    {
      Gateway = "10.100.0.1";
      Destination = "10.100.0.0/24";
    }
  ];
pkgs.runCommand "microvm-library-deployment" { } "touch $out"
