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
  evaluateWith =
    settings: extra:
    (import (pkgs.path + "/nixos/lib/eval-config.nix") {
      inherit pkgs;
      system = pkgs.stdenv.hostPlatform.system;
      modules = [
        ../modules/security/host-ingress.nix
        {
          system.stateVersion = "26.11";
          fileSystems."/" = {
            device = "none";
            fsType = "tmpfs";
          };
          boot.loader.grub.enable = false;
          systemd.services.fixture.serviceConfig.ExecStart = "${pkgs.coreutils}/bin/sleep infinity";
          sys.security.hostIngress = settings;
        }
        extra
      ];
    }).config;
  evaluate = settings: evaluateWith settings { };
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
    iptablesBackendAccepted =
      on.networking.firewall.backend == "iptables"
      && lib.all (a: a.assertion) on.assertions
      && on.systemd.services ? firewall;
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
        cfg = evaluateWith {
          enable = true;
          rules.fixture = rule "2";
        } { networking.nftables.enable = true; };
      in
      lib.any (a: !a.assertion && lib.hasPrefix "hostIngress currently" a.message) cfg.assertions;
    firewalldBackendRejected =
      let
        cfg =
          evaluateWith
            {
              enable = true;
              rules.fixture = rule "2";
            }
            {
              services.firewalld = {
                enable = true;
                # Keep Firewalld valid without enabling nftables.
                settings.FirewallBackend = "iptables";
              };
            };
      in
      cfg.networking.firewall.backend == "firewalld"
      && !cfg.networking.nftables.enable
      && lib.all (a: a.assertion || lib.hasPrefix "hostIngress currently" a.message) cfg.assertions
      && lib.any (a: !a.assertion && lib.hasPrefix "hostIngress currently" a.message) cfg.assertions;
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
    nativeBuildInputs = with pkgs; [
      python3
      bash
    ];
  }
  ''
    python3 -B ${./host_ingress_test.py} \
      ${pkgs.writeText "r07-start" current.extraCommands} \
      ${pkgs.writeText "r07-stop" current.extraStopCommands} \
      ${pkgs.writeText "r07-rotate" rotated.extraCommands}
    touch "$out"
  ''
