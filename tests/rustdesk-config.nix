{ pkgs, rustdeskPkgs }:
let
  inherit (pkgs.stdenv.hostPlatform) system;
  inherit (pkgs) lib;
  evaluate =
    hostModule: settings:
    import (pkgs.path + "/nixos/lib/eval-config.nix") {
      inherit pkgs system;
      specialArgs = {
        consts.tailscale.suffix = "example.invalid";
        inputs.nixpkgs-rustdesk.legacyPackages.${system} = rustdeskPkgs;
      };
      # Deliberately omit Home Manager and private inputs.
      modules = [
        ../modules/services/rustdesk-unattended.nix
        ../modules/security/secrets.nix
        hostModule
        settings
      ];
    };
  kaizer = evaluate ../hosts/kaizer/rustdesk.nix;
  enabled = (kaizer { sys.secrets.rustdeskServerPublicKeyFile = "/fixture/public-key"; }).config;
  disabled = (kaizer { sys.services.rustdeskUnattended.enable = lib.mkForce false; }).config;
  snowfall = (evaluate ../hosts/snowfall/rustdesk.nix { }).config;
  unit = enabled.systemd.services.rustdesk;
  package = enabled.sys.services.rustdeskUnattended.package;
  greeterTest = rustdeskPkgs.path + "/pkgs/by-name/ru/rustdesk-flutter/greeter_test.py";
  provision = pkgs.writeShellScript "rustdesk-provision-fixture" unit.preStart;
  source = pkgs.applyPatches {
    inherit (package) src patches;
  };
in
assert !(disabled.systemd.services ? rustdesk);
assert disabled.sys.secrets.rustdeskServerPublicKeyFile == null;
assert unit.serviceConfig.LoadCredential == [ "server-key:/fixture/public-key" ];
assert unit.serviceConfig.RuntimeDirectory == "rustdesk";
assert unit.serviceConfig.RuntimeDirectoryMode == "0755";
assert unit.serviceConfig.RuntimeDirectoryPreserve == "restart";
assert unit.environment.RUSTDESK_DRM_CAPTURE == "Y";
assert snowfall.systemd.services.rustdesk.environment.RUSTDESK_DRM_CAPTURE == "Y";
assert
  snowfall.sys.services.rustdeskUnattended.package.drvPath == rustdeskPkgs.rustdesk-flutter.drvPath;
assert
  package.patches
  == rustdeskPkgs.rustdesk-flutter.patches ++ [ ../hosts/kaizer/rustdesk-managed-settings.patch ];
assert lib.elem "drm" package.cargoBuildFeatures;
assert lib.elem "drm-wake" package.cargoBuildFeatures;
assert unit.serviceConfig.ExecStart == "${lib.getExe package} --service";
pkgs.runCommand "rustdesk-managed-settings-tests"
  {
    nativeBuildInputs = with pkgs; [
      python3
      rustc
      stdenv.cc
    ];
  }
  ''
    # Exercise Kaizer's patched client with the service environment and saved preferences.
    install -m 644 ${greeterTest} greeter_test.py
    patch --batch --fuzz=0 greeter_test.py < ${./rustdesk-greeter-env.patch}
    python3 greeter_test.py ${source}

    mkdir runtime credentials
    python3 ${./rustdesk_managed_settings_test.py} ${source}/libs/hbb_common/src/config.rs
    python3 ${./rustdesk_server_config_test.py} ${../hosts/kaizer/rustdesk-server-config.py}

    printf 'synthetic-public-key\n' > credentials/server-key
    RUNTIME_DIRECTORY="$PWD/runtime" CREDENTIALS_DIRECTORY="$PWD/credentials" ${provision}
    printf 'blizzard.example.invalid\nsynthetic-public-key\n' > expected
    cmp expected runtime/server-options
    test "$(stat -c %a runtime/server-options)" = 644
    touch "$out"
  ''
