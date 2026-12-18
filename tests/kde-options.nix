# Public-only evaluation; no runtime files are read or activated:
# nix eval --offline --impure --json --expr '
#   let
#     lock = builtins.fromJSON (builtins.readFile ./flake.lock);
#     source = name:
#       builtins.fetchTree lock.nodes.${lock.nodes.${lock.root}.inputs.${name}}.locked;
#   in (import ./tests/kde-options.nix {
#     pkgs = import (source "nixpkgs") { system = "x86_64-linux"; };
#     hmStable = source "hm-stable";
#   }).cases'
{ pkgs, hmStable }:
let
  inherit (pkgs) lib;
  hm = import "${hmStable}/lib" { inherit lib; };
  make =
    kde: extra:
    hm.homeManagerConfiguration {
      inherit pkgs;
      extraSpecialArgs.osConfig = { };
      modules = [
        ../home/desktop/kde.nix
        {
          home = {
            username = "kde-options-fixture";
            homeDirectory = "/tmp/kde-options-fixture";
            stateVersion = "26.05";
          };
          programs.ssh.enableDefaultConfig = false;
          hm.desktop.kde = kde;
        }
        extra
      ];
    };
  accepts =
    evaluation:
    let
      result = builtins.tryEval evaluation.config.home.username;
    in
    result.success && result.value == "kde-options-fixture";
  rejects = kde: !(builtins.tryEval (make kde { }).config.home.username).success;
  enabled = make { enable = true; } { };
  disabled = make { } { };
  additional =
    make
      {
        enable = true;
        extraPackages = with pkgs; [ hello ];
      }
      {
        home.sessionVariables.KDE_OPTIONS_FIXTURE = "native";
        xdg.configFile."kde-options-fixture".text = "Native Home Manager setting";
      };
  disabledAdditional = make { extraPackages = with pkgs; [ hello ]; } { };
  has =
    name: evaluation: lib.any (package: lib.getName package == name) evaluation.config.home.packages;

  desktop =
    extra:
    make { enable = lib.mkDefault true; } {
      imports = [
        ../home/programs/browsers.nix
        ../home/programs/gaming.nix
        ../home/programs/media.nix
        ../home/overrides/role/desktop.nix
        extra
      ];
      hm.programs = {
        gaming.enable = lib.mkDefault true;
        media.enable = lib.mkDefault true;
      };
    };
  defaults = desktop { };
  kaizer = desktop ../home/overrides/host/kaizer.nix;
  parentsOff = desktop {
    hm = {
      desktop.kde.enable = false;
      programs = {
        gaming.enable = false;
        media.enable = false;
      };
    };
  };
  optionalApps = [
    "yakuake"
    "bbe"
    "protonmail-desktop"
  ];
  siblings = [
    "kate"
    "discover-overlay"
    "spotify"
  ];
  packageNames =
    evaluation: builtins.sort builtins.lessThan (map lib.getName evaluation.config.home.packages);
  removesOnly =
    name: settings: packageNames (desktop settings) == lib.remove name (packageNames defaults);
  ghosttyFiles =
    evaluation:
    lib.filter (lib.hasInfix "ghostty") (builtins.attrNames evaluation.config.xdg.configFile);

  # Inspect the actual module's assertion text before Home Manager turns failed
  # assertions into an exception. The cases below also exercise that exception
  # through the real Home Manager entry point.
  removalAssertions =
    (lib.evalModules {
      specialArgs = { inherit pkgs; };
      modules = [
        ../home/desktop/kde.nix
        {
          options.assertions = lib.mkOption {
            type = lib.types.listOf lib.types.raw;
            default = [ ];
          };
          config = {
            _module.check = false;
            hm.desktop.kde.extraConfig = {
              fixture = true;
            };
          };
        }
      ];
    }).config.assertions;
  cases = {
    desktopIncludesDefaultApps = lib.all (name: has name defaults) (optionalApps ++ siblings);
    yakuakeOptOut = removesOnly "yakuake" { hm.desktop.kde.yakuake.enable = false; };
    bbeOptOut = removesOnly "bbe" { hm.programs.gaming.bbe.enable = false; };
    protonMailOptOut = removesOnly "protonmail-desktop" {
      hm.programs.media.protonmail-desktop.enable = false;
    };
    disabledParentsOmitApps = lib.all (name: !(has name parentsOff)) (optionalApps ++ siblings);
    kaizerOmitsSelectedApps = lib.all (name: !(has name kaizer)) (
      optionalApps
      ++ [
        "ghostty"
        "meld"
        "rendercv"
      ]
    );
    kaizerKeepsSiblingApps = lib.all (name: has name kaizer) (
      siblings
      ++ [
        "variety"
        "polychromatic"
      ]
    );
    kaizerDisablesDesktopGhostty =
      defaults.config.programs.ghostty.enable
      && has "ghostty" defaults
      && ghosttyFiles defaults != [ ]
      && !kaizer.config.programs.ghostty.enable
      && ghosttyFiles kaizer == [ ];
    enabledWithoutLegacyOptionEvaluates = accepts enabled;
    disabledWithoutLegacyOptionEvaluates = accepts disabled;
    extraPackagesStillAdd = has "kate" additional && has "hello" additional;
    disabledAddsNoKdeOrExtraPackages =
      !(has "kate" disabledAdditional) && !(has "hello" disabledAdditional);
    nativeSettingsWork =
      accepts additional
      && additional.config.home.sessionVariables.KDE_OPTIONS_FIXTURE == "native"
      && additional.config.xdg.configFile."kde-options-fixture".text == "Native Home Manager setting";
    enabledLegacySettingsRejected = rejects {
      enable = true;
      extraConfig = {
        fixture = true;
      };
    };
    enabledEmptyLegacySettingsRejected = rejects {
      enable = true;
      extraConfig = { };
    };
    disabledLegacySettingsRejected = rejects {
      enable = false;
      extraConfig = {
        fixture = true;
      };
    };
    disabledEmptyLegacySettingsRejected = rejects {
      enable = false;
      extraConfig = { };
    };
    migrationExplainsNativeReplacement = lib.any (
      entry:
      !entry.assertion
      && lib.hasInfix "hm.desktop.kde.extraConfig" entry.message
      && lib.hasInfix "native Home Manager options" entry.message
      && lib.hasInfix "never applied its settings" entry.message
    ) removalAssertions;
  };
  failures = builtins.attrNames (lib.filterAttrs (_: passed: !passed) cases);
in
assert lib.assertMsg (
  failures == [ ]
) "KDE-option contracts failed: ${lib.concatStringsSep ", " failures}";
pkgs.runCommand "kde-option-tests" { passthru = { inherit cases; }; } ''
  touch "$out"
''
