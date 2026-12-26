{ pkgs }:
let
  inherit (pkgs.stdenv.hostPlatform) system;
  inherit (pkgs) lib;
  # The dispatcher is real Linux PAM; exclude kernel audit transport in the
  # hermetic build sandbox. The normal audited PAM is also tested locally.
  fixturePam = pkgs.linux-pam.override { withAudit = false; };
  evaluate =
    settings:
    (import (pkgs.path + "/nixos/lib/eval-config.nix") {
      inherit pkgs system;
      modules = [
        ../modules/desktop/base.nix
        ../modules/desktop/flavors/kde.nix
        ../modules/desktop/sddm-theme.nix
        ../modules/security/kwallet-tpm.nix
        {
          networking.hostName = "fixture";
          sys.desktop.flavor = "kde";
          services.displayManager.autoLogin = {
            enable = true;
            user = "fixture";
          };
          users.users.fixture = {
            isNormalUser = true;
            uid = 1000;
          };
          users.users.other = {
            isNormalUser = true;
            uid = 1001;
          };
          system.stateVersion = "26.05";
        }
        settings
      ];
    }).config;
  bareDisabled =
    (import (pkgs.path + "/nixos/lib/eval-config.nix") {
      inherit pkgs system;
      modules = [
        ../modules/security/kwallet-tpm.nix
        { system.stateVersion = "26.05"; }
      ];
    }).config;
  disabled = evaluate { };
  wallet = {
    sys.security.kwalletTpm = {
      enable = true;
      users = [ "fixture" ];
    };
  };
  enabled = evaluate wallet;
  fallback = {
    services.displayManager.sddm.enable = true;
  };
  sddm = evaluate (wallet // fallback);
  plainSddm = evaluate (fallback // { sys.desktop.sddmTheme.enable = false; });
  other = evaluate {
    networking.hostName = lib.mkForce "another-host";
    services.displayManager.autoLogin.user = lib.mkForce "other";
    sys.security.kwalletTpm = {
      enable = true;
      users = [ "other" ];
    };
  };
  checkPam =
    manager: active: inactive:
    let
      service = "${manager}-autologin";
      enabledPam = active.security.pam.services;
      disabledPam = inactive.security.pam.services;
      rules = enabledPam.${service}.rules.auth;
      # Derive the bridge from the fixture's service, independently of the PAM rules.
      expectedPackage = pkgs.callPackage ../packages/kwallet-tpm {
        autologinService = service;
        allowedUsers = active.sys.security.kwalletTpm.users;
        systemd = active.systemd.package;
        inherit (active.sys.security.kwalletTpm) pcrs;
      };
      bridge = "${expectedPackage}/lib/security/pam_kwallet_tpm.so";
      kwallet = "${enabledPam.login.kwallet.package}/lib/security/pam_kwallet5.so";
      # Force the actual renderer and the inherited session chain, not only rule attrs.
      renderedLines =
        service:
        map (line: builtins.head (lib.splitString " #" line)) (
          lib.splitString "\n" enabledPam.${service}.text
        );
      renderedAutologin = renderedLines service;
      expectedHandoff = [
        "auth [success=ok default=1] ${bridge}"
        "auth optional ${kwallet}"
        "auth optional ${bridge} clear"
      ];
    in
    assert !(disabledPam.${service}.rules.auth ? kwallet-tpm-token);
    assert lib.any (i: lib.sublist i 3 renderedAutologin == expectedHandoff) (
      lib.range 0 (builtins.length renderedAutologin - 3)
    );
    assert lib.elem "session include ${manager}" renderedAutologin;
    assert lib.elem "session include login" (renderedLines manager);
    assert lib.elem "session optional ${kwallet}" (renderedLines "login");
    assert rules.kwallet-tpm-token.order == rules.permit.order + 10;
    assert rules.kwallet-tpm-wallet.order == rules.kwallet-tpm-token.order + 10;
    assert rules.kwallet-tpm-clear.order == rules.kwallet-tpm-wallet.order + 10;
    assert rules.kwallet-tpm-token.control == "[success=ok default=1]";
    assert rules.kwallet-tpm-wallet.control == "optional";
    assert rules.kwallet-tpm-clear.control == "optional";
    assert rules.kwallet-tpm-clear.args == [ "clear" ];
    assert enabledPam.login.text == disabledPam.login.text;
    assert enabledPam.${manager}.text == disabledPam.${manager}.text;
    assert enabledPam.${service}.rules.session == disabledPam.${service}.rules.session;
    true;
  hasTheme = lib.any (p: (p.pname or "") == "sddm-astronaut");
  hasNumLockSeed =
    cfg:
    lib.any (lib.hasPrefix "C /var/lib/plasmalogin/.config/kcminputrc ") cfg.systemd.tmpfiles.rules;
  moduleValid =
    config:
    lib.all (a: a.assertion || !(lib.hasPrefix "sys.security.kwalletTpm:" a.message)) config.assertions;
  invalidPolicy = evaluate {
    sys.security.kwalletTpm = {
      enable = true;
      users = [ "fixture" ];
      pcrs = [ 7 ];
    };
  };
  invalidUser = evaluate {
    sys.security.kwalletTpm = {
      enable = true;
      users = [ "root" ];
    };
  };
  installedPackage =
    cfg:
    lib.findFirst (
      p: (p.pname or "") == "kwallet-tpm"
    ) (throw "enabled module did not install enrollment") cfg.environment.systemPackages;
in
assert !(bareDisabled.security.pam.services ? sddm-autologin);
assert !(bareDisabled.security.pam.services ? plasmalogin-autologin);
assert enabled.services.displayManager.plasma-login-manager.enable;
assert !enabled.services.displayManager.sddm.enable;
assert !(enabled.security.pam.services ? sddm-autologin);
assert !sddm.services.displayManager.plasma-login-manager.enable;
assert !(sddm.security.pam.services ? plasmalogin-autologin);
assert sddm.services.displayManager.sddm.wayland.enable;
assert sddm.services.displayManager.sddm.wayland.compositor == "kwin";
assert sddm.services.displayManager.sddm.autoNumlock;
assert sddm.services.displayManager.sddm.theme == "sddm-astronaut-theme";
assert hasNumLockSeed enabled && !hasNumLockSeed sddm;
assert hasTheme sddm.environment.systemPackages && hasTheme sddm.fonts.packages;
assert lib.all (cfg: !hasTheme cfg.environment.systemPackages && !hasTheme cfg.fonts.packages) [
  enabled
  plainSddm
];
assert checkPam "plasmalogin" enabled disabled;
assert checkPam "sddm" sddm plainSddm;
assert moduleValid enabled && moduleValid other && moduleValid sddm;
assert !(moduleValid invalidPolicy) && !(moduleValid invalidUser);
assert lib.elem "d /var/lib/kwallet-tpm 0700 root root - -" enabled.systemd.tmpfiles.rules;
pkgs.runCommand "kwallet-tpm-tests"
  {
    nativeBuildInputs = with pkgs; [
      binutils
      python3
      stdenv.cc
      (installedPackage enabled)
    ];
    buildInputs = [ fixturePam ];
  }
  ''
    mkdir -p source/packages/kwallet-tpm source/tests
    cp ${../packages/kwallet-tpm/enroll.py} source/packages/kwallet-tpm/enroll.py
    cp ${../packages/kwallet-tpm/pam_kwallet_tpm.c} source/packages/kwallet-tpm/pam_kwallet_tpm.c
    cp ${./kwallet_tpm_test.py} source/tests/kwallet_tpm_test.py
    cp ${./kwallet_tpm_pam_fixture.c} source/tests/kwallet_tpm_pam_fixture.c
    export PAM_PREFIX=${fixturePam}
    python3 -B source/tests/kwallet_tpm_test.py
    kwallet-tpm-enroll --help >/dev/null
    # The synthetic PAM fixtures supply their own header. Check the service
    # compiled into each installed bridge independently of the package generator.
    checkBridge() {
      local package=$1 expected=$2 unexpected=$3
      strings -a "$package/lib/security/pam_kwallet_tpm.so" > bridge-strings
      if ! grep -Fxq "$expected" bridge-strings || grep -Fxq "$unexpected" bridge-strings; then
        echo "$package: PAM bridge must contain $expected and omit $unexpected" >&2
        exit 1
      fi
    }
    checkBridge ${installedPackage enabled} plasmalogin-autologin sddm-autologin
    checkBridge ${installedPackage sddm} sddm-autologin plasmalogin-autologin
    touch "$out"
  ''
