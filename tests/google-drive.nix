# Public fixtures only: no provider credentials are read or decrypted.
{
  pkgs,
  hmStable,
  sopsModule,
}:
let
  inherit (pkgs) lib;
  hm = import "${hmStable}/lib" { inherit lib; };
  key = "accounts/google-drive/provider";
  make =
    settings:
    (hm.homeManagerConfiguration {
      inherit pkgs;
      extraSpecialArgs.inputs.nix-secrets.secrets.secretsFile =
        pkgs.writeText "public-sops-fixture.yaml" "{}";
      modules = [
        ../home/accounts/google-drive.nix
        ../home/security/sops.nix
        sopsModule
        {
          options.hm.desktop.kde.enable = lib.mkOption {
            type = lib.types.bool;
            default = true;
          };
          config = {
            home = {
              username = "google-drive-fixture";
              homeDirectory = "/tmp/google-drive-fixture";
              stateVersion = "26.11";
            };
            programs.ssh.enableDefaultConfig = false;
            hm.security.sops.enable = lib.mkDefault true;
            sops.validateSopsFiles = false;
          };
        }
        settings
      ];
    }).config;
  enabled = make { hm.accounts.googleDrive.enable = true; };
  providerSecret = enabled.sops.secrets.${key};
  sopsService = enabled.systemd.user.services.sops-nix;
  gpg = make {
    hm.accounts.googleDrive.enable = true;
    sops.gnupg.home = "/tmp/google-drive-fixture/.gnupg";
    sops.age.keyFile = lib.mkForce null;
  };
  disabled = make { };
  noSops = make {
    hm.accounts.googleDrive.enable = true;
    hm.security.sops.enable = false;
  };
  noKde = make {
    hm.accounts.googleDrive.enable = true;
    hm.desktop.kde.enable = false;
  };
  custom = make {
    hm.accounts.googleDrive = {
      enable = true;
      providerSopsSecret = "custom/google/provider";
    };
    xdg.dataHome = "/tmp/drive-custom-data";
  };
  withThunderbird = make {
    imports = [
      ../home/accounts/online.nix
      ../home/accounts/email.nix
      ../home/accounts/calendar.nix
      ../home/accounts/contact.nix
    ];
    hm.accounts.googleDrive.enable = true;
    hm.accounts.online = {
      enable = true;
      accounts.fixture = {
        provider = "gmail";
        address = "fixture@example.invalid";
      };
    };
  };
  system =
    flavor:
    (lib.evalModules {
      specialArgs = { inherit pkgs; };
      modules = [
        ../modules/desktop/flavors/kde.nix
        {
          options.environment.systemPackages = lib.mkOption {
            type = lib.types.listOf lib.types.package;
            default = [ ];
          };
          options.sys.desktop.flavor = lib.mkOption {
            type = lib.types.str;
          };
          config = {
            _module.check = false;
            sys.desktop.flavor = flavor;
          };
        }
      ];
    }).config;
  packageNames = cfg: map lib.getName cfg.environment.systemPackages;
  signonRuntime =
    lib.findFirst (p: lib.getName p == "signond-with-oauth2") null
      (system "kde").environment.systemPackages;
  # Include the incomplete package as a competing provider, as can happen when
  # other KDE packages propagate it. Exercise the declared package priority.
  signonProfile = pkgs.buildEnv {
    name = "google-drive-signon-profile";
    paths = [
      signonRuntime
      pkgs.kdePackages.signond
    ];
    pathsToLink = [
      "/bin"
      "/share/dbus-1/services"
    ];
  };
  nativePackages = [
    "kaccounts-integration"
    "kaccounts-providers"
    "kio-gdrive"
    "signond-with-oauth2"
  ];
  preSessionDependency =
    cfg:
    let
      service = cfg.systemd.user.services.sops-nix;
      files = cfg.xdg.configFile;
      sessionLink = "systemd/user/graphical-session-pre.target.wants/sops-nix.service";
    in
    service.Service.Type == "oneshot"
    && lib.elem "graphical-session-pre.target" (service.Unit.Before or [ ])
    && lib.elem "graphical-session-pre.target" service.Install.WantedBy
    && builtins.hasAttr sessionLink files
    && files.${sessionLink}.enable
    && files.${sessionLink}.source == files."systemd/user/sops-nix.service".source;
  cases = {
    enabledEvaluates = lib.all (entry: entry.assertion) enabled.assertions;
    secretKey = providerSecret.key == key;
    privateMode = providerSecret.mode == "0400";
    providerSearchPath =
      providerSecret.path == "/tmp/google-drive-fixture/.local/share/accounts/providers/google.provider";
    customPathAndKey =
      custom.sops.secrets."custom/google/provider".path
      == "/tmp/drive-custom-data/accounts/providers/google.provider";
    ageProviderPrecedesGraphicalSession = preSessionDependency enabled;
    ageProviderRetainsDefaultTarget =
      lib.elem "default.target" sopsService.Unit.Before
      && lib.elem "default.target" sopsService.Install.WantedBy
      && builtins.hasAttr "systemd/user/default.target.wants/sops-nix.service" enabled.xdg.configFile;
    gpgProviderPrecedesGraphicalSession =
      lib.all (entry: entry.assertion) gpg.assertions && preSessionDependency gpg;
    disabledRegistersNoSecret = !(builtins.hasAttr key disabled.sops.secrets);
    disabledLeavesSessionUnchanged =
      !(builtins.hasAttr "systemd/user/graphical-session-pre.target.wants/sops-nix.service" disabled.xdg.configFile);
    sopsRequired = !(builtins.tryEval noSops.home.username).success;
    kdeRequired = !(builtins.tryEval noKde.home.username).success;
    packagesAreSystemWide = lib.all (name: lib.elem name (packageNames (system "kde"))) nativePackages;
    signonRuntimeDeclared = signonRuntime != null;
    nonKdeReceivesNoPackages = (system "gnome").environment.systemPackages == [ ];
    noUserPackageInstall = lib.all (
      p: !(lib.elem (lib.getName p) nativePackages)
    ) enabled.home.packages;
    coexistsWithThunderbird =
      withThunderbird.programs.thunderbird.enable
      && !withThunderbird.home.file.".thunderbird/profiles.ini".enable
      && builtins.hasAttr key withThunderbird.sops.secrets;
  };
  failures = lib.attrNames (lib.filterAttrs (_: passed: !passed) cases);
in
assert lib.assertMsg (
  failures == [ ]
) "Google Drive contracts failed: ${lib.concatStringsSep ", " failures}";
pkgs.runCommand "google-drive-tests"
  {
    nativeBuildInputs = [ pkgs.python3 ];
    passthru = { inherit cases; };
  }
  ''
    mkdir -p scripts tests
    cp ${../scripts/google_drive_provider.py} scripts/google_drive_provider.py
    cp ${./google_drive_provider_test.py} tests/google_drive_provider_test.py
    python3 -B -m unittest discover -s tests -p 'google_drive_provider_test.py'
    python3 -B ${./google_drive_signon_test.py} ${signonProfile}
    export KDE_GOOGLE_PROVIDER_ARCHIVE=${pkgs.kdePackages.kaccounts-providers.src}
    python3 -B - <<'PY'
    import os
    import tarfile
    from scripts.google_drive_provider import provider_xml

    with tarfile.open(os.environ["KDE_GOOGLE_PROVIDER_ARCHIVE"]) as archive:
        templates = [entry for entry in archive.getmembers() if entry.name.endswith("/providers/google.provider.in")]
        assert len(templates) == 1
        template = archive.extractfile(templates[0]).read().decode()
    provider_xml(template, {"installed": {"client_id": "fixture", "client_secret": "test-secret"}})
    print("Locked KDE provider template accepted")
    PY
    touch "$out"
  ''
