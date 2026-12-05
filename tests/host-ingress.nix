{ pkgs }:
let
  inherit (pkgs) lib;
  rule = last: {
    protocol = "tcp";
    port = 18080;
    services = [ "fixture" ];
    ipv4 = [
      {
        interface = "tailscale0";
        source = "192.0.2.${last}/32";
        destination = "192.0.2.1/32";
      }
    ];
    ipv6 = [
      {
        interface = "tailscale0";
        source = "fd00:7::${last}/128";
        destination = "fd00:7::1/128";
      }
    ];
  };
  evaluate =
    settings:
    (import (pkgs.path + "/nixos/lib/eval-config.nix") {
      inherit pkgs;
      system = pkgs.stdenv.hostPlatform.system;
      modules = [
        ../modules/security/host-ingress.nix
        {
          system.stateVersion = "26.11";
          sys.security.hostIngress = settings;
        }
      ];
    }).config;
  off = evaluate { };
  on = evaluate {
    enable = true;
    rules.fixture = rule "2";
  };
  guard =
    last:
    import ../lib/host-ingress-guard.nix {
      inherit lib;
      rules = [ (rule last // { name = "fixture"; }) ];
    };
  current = guard "2";
  rotated = guard "3";
  assertions = {
    offHasNoGuard = !(lib.hasInfix "R07_" off.networking.firewall.extraCommands);
    neverOpensPorts =
      on.networking.firewall.allowedTCPPorts == [ ] && on.networking.firewall.allowedUDPPorts == [ ];
    listenerStartupGated =
      lib.elem "firewall.service" on.systemd.services.fixture.requires
      && lib.elem "firewall.service" on.systemd.services.fixture.after;
    emptyPolicyRejected =
      lib.any (a: !a.assertion && lib.hasPrefix "hostIngress requires" a.message)
        (evaluate { enable = true; }).assertions;
    nftBackendRejected =
      let
        cfg =
          (import (pkgs.path + "/nixos/lib/eval-config.nix") {
            inherit pkgs;
            system = pkgs.stdenv.hostPlatform.system;
            modules = [
              ../modules/security/host-ingress.nix
              {
                sys.security.hostIngress = {
                  enable = true;
                  rules.fixture = rule "2";
                };
                networking.nftables.enable = true;
              }
            ];
          }).config;
      in
      lib.any (a: !a.assertion && lib.hasPrefix "hostIngress currently" a.message) cfg.assertions;
    duplicateTupleRejected =
      lib.any (a: !a.assertion && lib.hasPrefix "hostIngress permits" a.message)
        (evaluate {
          enable = true;
          rules = {
            a = rule "2";
            b = rule "3";
          };
        }).assertions;
  };
in
assert lib.assertMsg (lib.all (value: value) (
  lib.attrValues assertions
)) "Host ingress module contracts failed";
pkgs.runCommand "host-ingress-tests"
  {
    nativeBuildInputs = [
      pkgs.python3
      pkgs.bash
    ];
  }
  ''
    python3 -B ${./host_ingress_test.py} \
      ${pkgs.writeText "r07-start" current.extraCommands} \
      ${pkgs.writeText "r07-stop" current.extraStopCommands} \
      ${pkgs.writeText "r07-rotate" rotated.extraCommands}
    touch "$out"
  ''
