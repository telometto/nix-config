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
  guests = import ../vms/flake-microvms.nix {
    inherit inputs system consts;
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
  baseline =
    cfg:
    cfg ? microvmServices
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
    name: mountPoint:
    let
      cfg = cfgs.${name};
      volumes = map (v: { inherit (v) image mountPoint size; }) cfg.microvm.volumes;
    in
    lib.sort (a: b: a.image < b.image) volumes == lib.sort (a: b: a.image < b.image) [
      {
        image = "${name}-state.img";
        inherit mountPoint;
        size = 10240;
      }
      {
        image = "persist.img";
        mountPoint = "/persist";
        size = 64;
      }
    ];
  inherit (cfgs) actual;
  seerr = cfgs.overseerr;
  arrMatches =
    name:
    let
      cfg = cfgs.${name};
      service = cfg.services.${name};
      unit = cfg.systemd.services.${name}.serviceConfig;
    in
    cfg.microvmServices.${name}.enable
    && service.enable
    && !service.openFirewall
    && service.dataDir == "/var/lib/${name}"
    &&
      (if name == "bazarr" then service.listenPort else service.settings.server.port)
      == registry.${name}.port
    && unit.DynamicUser == false
    && unit.UMask == "002"
    && builtins.elem "users" unit.SupplementaryGroups
    && stateMatches name "/var/lib/${name}"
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
        !cfg.microvmServices.${name}.enable
        && !cfg.services.${name}.enable
        && cfg.systemd.services.${name}.wantedBy == [ "multi-user.target" ]
        && cfg.systemd.services.${name}.serviceConfig.Group == "users"
      )
      [
        "qbittorrent"
        "sabnzbd"
      ];
  actualState =
    stateMatches "actual" "/var/lib/private/actual"
    && actual.services.actual.settings.dataDir == "/var/lib/actual"
    && actual.services.actual.settings.port == 11051
    && actual.systemd.services.actual.serviceConfig.DynamicUser
    && actual.systemd.services.actual.serviceConfig.StateDirectory == "actual";
  arrStateAndOwnership = lib.all arrMatches arrNames;
  ombiState =
    stateMatches "ombi" "/var/lib/ombi"
    && cfgs.ombi.services.ombi.port == 11041
    && !cfgs.ombi.services.ombi.openFirewall;
  tautulliState =
    stateMatches "tautulli" "/var/lib/tautulli"
    && cfgs.tautulli.services.tautulli.port == 11042
    && cfgs.tautulli.services.tautulli.configFile == "/var/lib/tautulli/config.ini";
  seerrLegacyState =
    stateMatches "overseerr" "/var/lib/overseerr"
    && seerr.services.seerr.port == 11040
    && seerr.services.seerr.configDir == "/var/lib/overseerr"
    && !seerr.systemd.services.seerr.serviceConfig.DynamicUser
    && seerr.systemd.services.seerr.serviceConfig.User == "seerr"
    && seerr.systemd.services.seerr.serviceConfig.StateDirectory == "overseerr";
}
