# Public-only build, without evaluating the deployment flake or private input:
# nix build --impure --no-link --expr '
#   let source = ref: builtins.getFlake ref;
#   in import ./tests/codex-mutable-settings.nix {
#     nixpkgs = source "github:NixOS/nixpkgs/nixos-26.11";
#     homeManager = source "github:nix-community/home-manager/release-26.11";
#   }'
{
  nixpkgs,
  homeManager,
  system ? "x86_64-linux",
}:
let
  pkgs = import nixpkgs { inherit system; };
  inherit (pkgs) lib;
  hm = import "${homeManager}/lib" { inherit lib; };
  home = "/tmp/codex-activation-fixture";
  make =
    preferXdgDirectories: codex:
    (hm.homeManagerConfiguration {
      inherit pkgs;
      extraSpecialArgs.inputs.hm-stable = homeManager;
      modules = [
        ../home/programs/codex.nix
        {
          home = {
            username = "codex-fixture";
            homeDirectory = home;
            stateVersion = "26.05";
            inherit preferXdgDirectories;
          };
          programs.codex = {
            package = null;
            settings = {
              model = "declared-model";
              mcp_servers = {
                to_stdio.command = "fixture-server";
                to_http.url = "https://example.invalid/mcp";
              };
            };
            context = "Public fixture context";
          }
          // codex;
        }
      ];
    }).config;
  enabled =
    xdg: mutable:
    make xdg {
      enable = true;
      mutableSettings = mutable;
    };
  fixtures = builtins.listToAttrs (
    map
      (
        xdg:
        let
          cfg = enabled xdg true;
        in
        {
          name = if xdg then "xdg" else "legacy";
          value = {
            prefix = if xdg then ".config/codex" else ".codex";
            merge = cfg.home.activation.codexMutableSettings.data;
          };
        }
      )
      [
        false
        true
      ]
  );
  compatibility = lib.genAttrs [ "legacy" "xdg" "immutable" "disabled" ] (
    name:
    let
      xdg = name != "legacy";
      cfg = if name == "disabled" then make xdg { } else enabled xdg (name != "immutable");
      prefix = if xdg then ".config/codex" else ".codex";
      targets = map (file: lib.removePrefix "/" file.target) (builtins.attrValues cfg.home.file);
      active = name != "disabled";
      mutable = active && name != "immutable";
      summary = {
        assertions = lib.all (entry: entry.assertion) cfg.assertions;
        enabled = cfg.programs.codex.enable == active;
        directory =
          (cfg.home.sessionVariables.CODEX_HOME or null)
          == (if active && xdg then "${home}/.config/codex" else null);
        context = lib.elem "${prefix}/AGENTS.md" targets == active;
        mutableActivation = (cfg.home.activation ? codexMutableSettings) == mutable;
        immutableFile = lib.elem "${prefix}/config.toml" targets == (active && !mutable);
        disabledActivation =
          active
          || lib.all (entry: !(lib.hasInfix "codex" (lib.toLower entry))) (
            builtins.attrNames cfg.home.activation
          );
      };
    in
    assert lib.assertMsg (lib.all (value: value) (
      builtins.attrValues summary
    )) "Codex ${name} compatibility failed";
    summary
  );
  manifest = pkgs.writeText "codex-activation-fixtures.json" (
    builtins.toJSON {
      inherit fixtures home;
      bashLibrary = "${homeManager}/lib/bash/home-manager.sh";
      storeTarget = "${homeManager}/flake.nix";
      mv = lib.getExe' pkgs.coreutils "mv";
      cp = lib.getExe' pkgs.coreutils "cp";
      chown = lib.getExe' pkgs.coreutils "chown";
      setfacl = lib.getExe' pkgs.acl "setfacl";
    }
  );
in
pkgs.runCommand "codex-mutable-settings-tests"
  {
    nativeBuildInputs = [
      pkgs.python3
      pkgs.bash
      pkgs.acl
    ];
    passthru = { inherit manifest; };
  }
  ''
    mkdir -p "$out"
    cp ${pkgs.writeText "codex-compatibility.json" (builtins.toJSON compatibility)} "$out/compatibility.json"
    python ${./codex_activation.py} ${manifest}
  ''
