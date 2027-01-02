# Exercise the actual deployment guests using public fixture values only.
{
  inputs,
  system ? "x86_64-linux",
}:
let
  inherit (inputs.nixpkgs) lib;
  consts = import ../lib/constants.nix;
  registry = import ../vms/vm-registry.nix { inherit consts; };
  fixtureKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA public-fixture";
  # Model runtime declarations only: these fixtures never read a secret file or
  # import the private input, and do not install/decrypt credentials.
  fixtureInputs = inputs // {
    nix-secrets.secrets.secretsFile = "/public-fixture/unused.yaml";
    sops-nix.nixosModules.sops =
      { lib, ... }:
      {
        options.sops = {
          defaultSopsFile = lib.mkOption { type = lib.types.str; };
          defaultSopsFormat = lib.mkOption { type = lib.types.str; };
          useSystemdActivation = lib.mkOption { type = lib.types.bool; };
          age.sshKeyPaths = lib.mkOption { type = lib.types.listOf lib.types.str; };
          secrets = lib.mkOption {
            default = { };
            type = lib.types.attrsOf (
              lib.types.submodule (
                { name, ... }:
                {
                  options = {
                    path = lib.mkOption {
                      type = lib.types.str;
                      default = "/run/secrets/${name}";
                    };
                    mode = lib.mkOption {
                      type = lib.types.str;
                      default = "0400";
                    };
                    owner = lib.mkOption {
                      type = lib.types.str;
                      default = "root";
                    };
                    group = lib.mkOption {
                      type = lib.types.str;
                      default = "root";
                    };
                    restartUnits = lib.mkOption {
                      type = lib.types.listOf lib.types.str;
                      default = [ ];
                    };
                  };
                }
              )
            );
          };
        };
      };
  };
  guests = import ../vms/flake-microvms.nix {
    inputs = fixtureInputs;
    inherit system consts;
    VARS = {
      users.zeno.sshPubKey = fixtureKey;
      domains.public = "example.invalid";
    };
  };
  guest =
    name:
    (guests."${name}-vm".extendModules {
      # Package-forward pins are deployment policy, checked by private CI. These
      # fixtures exercise the same guest modules with the locked primary input.
      modules = [ { sys.overlays.enable = false; } ];
    }).config;
  arrNames = [
    "bazarr"
    "lidarr"
    "prowlarr"
    "radarr"
    "readarr"
    "sonarr"
  ];
  migrated = arrNames ++ [
    "actual"
    "adguard"
    "pocket-id"
    "ombi"
    "tautulli"
    "overseerr"
  ];
  profile = name: if name == "overseerr" then "seerr" else name;
  cfgs = lib.genAttrs migrated guest;
  baselineGuest =
    reg:
    (inputs.nix-microvms.lib.mkMicrovm {
      inherit inputs system;
      specialArgs.VARS.users.zeno.sshPubKey = fixtureKey;
      modules = [
        ../vms/base.nix
        (import ../vms/mkMicrovmConfig.nix reg)
      ];
    }).config;
  assertionsHold =
    cfg:
    let
      failures = map (check: check.message) (lib.filter (check: !check.assertion) cfg.assertions);
    in
    lib.assertMsg (failures == [ ]) "${cfg.networking.hostName}: ${lib.concatStringsSep "; " failures}";
  baseline =
    cfg:
    assertionsHold cfg
    && cfg ? microvmServices
    && cfg.microvmServices.admin.enable
    && cfg.users.users.admin.isNormalUser
    && cfg.users.users.admin.openssh.authorizedKeys.keys == [ fixtureKey ]
    && cfg.users.users.admin.extraGroups == [ "wheel" ]
    &&
      map (key: key.path) cfg.services.openssh.hostKeys == [
        "/persist/ssh/ssh_host_ed25519_key"
        "/persist/ssh/ssh_host_rsa_key"
      ]
    && cfg.services.openssh.settings.PermitRootLogin == "no"
    && !cfg.services.openssh.settings.PasswordAuthentication
    && !cfg.services.openssh.settings.KbdInteractiveAuthentication
    && cfg.zramSwap.enable
    && cfg.zramSwap.algorithm == "zstd"
    && cfg.zramSwap.memoryPercent == 25
    && !cfg.systemd.coredump.enable
    && cfg.boot.kernel.sysctl."net.ipv4.conf.all.rp_filter" == 1
    && cfg.boot.kernel.sysctl."kernel.kptr_restrict" == 2
    && cfg.system.stateVersion == "24.11"
    && builtins.length (builtins.filter (s: s.tag == "ro-store") cfg.microvm.shares) == 1
    && (builtins.head (builtins.filter (s: s.tag == "ro-store") cfg.microvm.shares)).readOnly
    && !(builtins.any (v: v.image == "ssh-host-keys.img") cfg.microvm.volumes);
  stateMatches =
    name: mountPoint: size:
    let
      cfg = cfgs.${name};
      volumes = map (v: { inherit (v) image mountPoint size; }) cfg.microvm.volumes;
    in
    lib.sort (a: b: a.image < b.image) volumes == lib.sort (a: b: a.image < b.image) [
      {
        image = "${name}-state.img";
        inherit mountPoint size;
      }
      {
        image = "persist.img";
        mountPoint = "/persist";
        size = 64;
      }
    ];
  inherit (cfgs) actual;
  seerr = cfgs.overseerr;
  actualUnit = actual.systemd.services.actual.serviceConfig;
  adguard = cfgs.adguard.services.adguardhome;
  adguardUnit = cfgs.adguard.systemd.services.adguardhome.serviceConfig;
  pocketId = cfgs.pocket-id.services.pocket-id;
  pocketIdUnit = cfgs.pocket-id.systemd.services.pocket-id.serviceConfig;
  seerrUnit = seerr.systemd.services.seerr.serviceConfig;
  arrMatches =
    name:
    let
      cfg = cfgs.${name};
      service = cfg.services.${name};
      unit = cfg.systemd.services.${name}.serviceConfig;
    in
    cfg.microvmServices.${name}.enable
    && service.enable
    && service.openFirewall
    && lib.elem registry.${name}.port cfg.networking.firewall.allowedTCPPorts
    && cfg.services.prometheus.exporters."exportarr-${name}".openFirewall
    && lib.hasInfix "--dport ${toString cfg.sys.services.arrExporter.${name}.port} " cfg.networking.firewall.extraCommands
    && service.dataDir == "/var/lib/${name}"
    &&
      (if name == "bazarr" then service.settings.general.port else service.settings.server.port)
      == registry.${name}.port
    && unit.DynamicUser == false
    && unit.UMask == "002"
    && builtins.elem "users" unit.SupplementaryGroups
    && stateMatches name "/var/lib/${name}" 10240
    && (
      if name == "prowlarr" then
        builtins.length cfg.microvm.shares == 1
      else
        builtins.any (
          s: s.source == "/rpool/unenc/media/data" && s.mountPoint == "/data" && s.tag == "media-data"
        ) cfg.microvm.shares
    )
    && cfg.sys.services.arrExporter.${name}.enable
    && cfg.sys.services.arrExporter.${name}.arrPort == registry.${name}.port;
in
{
  usesLibraryProfiles = lib.all (
    name: cfgs.${name} ? microvmServices && cfgs.${name}.microvmServices.${profile name}.enable
  ) migrated;
  preservedBaseline = lib.all baseline (builtins.attrValues cfgs);
  registryResourcesOverrideLibraryDefaults = lib.all (
    reg:
    let
      cfg = baselineGuest reg;
    in
    cfg.microvm.mem == reg.mem
    && cfg.microvm.vcpu == (reg.vcpu or 1)
    && cfg.microvm.vsock.cid == reg.cid
    && baseline cfg
  ) (builtins.attrValues registry);
  customTorrentUnitsRemainCustom =
    lib.all
      (
        name:
        let
          cfg = guest name;
        in
        assertionsHold cfg
        && !cfg.microvmServices.${name}.enable
        && !cfg.services.${name}.enable
        && cfg.systemd.services.${name}.wantedBy == [ "multi-user.target" ]
        && cfg.systemd.services.${name}.serviceConfig.Group == "users"
      )
      [
        "qbittorrent"
        "sabnzbd"
      ];
  servicePorts =
    lib.all
      (
        name:
        let
          cfg = cfgs.${name};
        in
        cfg.services.${profile name}.openFirewall
        && lib.elem registry.${name}.port cfg.networking.firewall.allowedTCPPorts
      )
      [
        "actual"
        "ombi"
        "overseerr"
        "tautulli"
      ];
  flaresolverrPort =
    cfgs.prowlarr.services.flaresolverr.openFirewall
    && lib.elem registry.flaresolverr.port cfgs.prowlarr.networking.firewall.allowedTCPPorts;
  actualState =
    stateMatches "actual" "/var/lib/private/actual" 10240
    && actual.services.actual.settings.dataDir == "/var/lib/actual"
    && actual.services.actual.settings.port == 11051
    && actualUnit.DynamicUser
    && actualUnit.StateDirectory == "actual";
  adguardState =
    stateMatches "adguard" "/var/lib/private/AdGuardHome" 10240
    && adguard.enable
    && adguard.port == 11010
    && adguard.mutableSettings
    && adguard.settings.dns.bind_hosts == [ "10.100.0.10" ]
    && adguardUnit.DynamicUser
    && adguardUnit.StateDirectory == "AdGuardHome";
  pocketIdState =
    stateMatches "pocket-id" "/var/lib/pocket-id" 2048
    && pocketId.enable
    && pocketId.dataDir == "/var/lib/pocket-id"
    && pocketId.settings.PORT == 11081
    && pocketId.settings.APP_URL == "https://id.example.invalid"
    && pocketId.settings.DB_CONNECTION_STRING == "/var/lib/pocket-id/pocket-id.db"
    && pocketId.settings.UPLOAD_PATH == "/var/lib/pocket-id/uploads"
    && pocketIdUnit.User == "pocket-id"
    && pocketIdUnit.Group == "pocket-id"
    && pocketIdUnit.WorkingDirectory == "/var/lib/pocket-id";
  arrStateAndOwnership = lib.all arrMatches arrNames;
  ombiState = stateMatches "ombi" "/var/lib/ombi" 10240 && cfgs.ombi.services.ombi.port == 11041;
  tautulliState =
    stateMatches "tautulli" "/var/lib/tautulli" 10240
    && cfgs.tautulli.services.tautulli.port == 11042
    && cfgs.tautulli.services.tautulli.configFile == "/var/lib/tautulli/config.ini";
  seerrLegacyState =
    stateMatches "overseerr" "/var/lib/overseerr" 10240
    && seerr.services.seerr.port == 11040
    && seerr.services.seerr.configDir == "/var/lib/overseerr"
    && !seerrUnit.DynamicUser
    && seerrUnit.User == "seerr"
    && seerrUnit.StateDirectory == "overseerr";
}
