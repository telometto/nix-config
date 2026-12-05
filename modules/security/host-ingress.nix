{ config, lib, ... }:
let
  cfg = config.sys.security.hostIngress;
  peer =
    pattern:
    lib.types.submodule {
      options = {
        interface = lib.mkOption { type = lib.types.strMatching "[A-Za-z0-9_.:-]{1,15}"; };
        source = lib.mkOption { type = lib.types.strMatching pattern; };
        destination = lib.mkOption { type = lib.types.strMatching pattern; };
      };
    };
  ipv4 = peer "[0-9.]+/[0-9]{1,2}";
  ipv6 = peer "[0-9a-fA-F:]+/[0-9]{1,3}";
  rules = lib.mapAttrsToList (name: rule: rule // { inherit name; }) cfg.rules;
  guards = import ../../lib/host-ingress-guard.nix { inherit lib rules; };
  services = lib.unique (lib.concatMap (rule: rule.services) rules);
in
{
  options.sys.security.hostIngress = {
    enable = lib.mkEnableOption "explicit dual-family host ingress guards before Tailscale INPUT";
    rules = lib.mkOption {
      default = { };
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            protocol = lib.mkOption {
              type = lib.types.enum [
                "tcp"
                "udp"
              ];
            };
            port = lib.mkOption { type = lib.types.port; };
            ipv4 = lib.mkOption {
              type = lib.types.listOf ipv4;
              default = [ ];
            };
            ipv6 = lib.mkOption {
              type = lib.types.listOf ipv6;
              default = [ ];
            };
            services = lib.mkOption {
              type = lib.types.listOf (lib.types.strMatching "[A-Za-z0-9_@.:-]+");
              description = "All owning systemd service names without .service; startup requires a successful firewall.";
            };
          };
        }
      );
      description = "Explicit host listener policies; empty family lists deny that family. Addresses are CIDRs; invalid CIDRs fail kernel rule installation with transition denies retained.";
    };
  };
  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = rules != [ ] && lib.all (rule: rule.services != [ ]) rules;
        message = "hostIngress requires explicit listener rules and owning services";
      }
      {
        assertion =
          lib.length (lib.unique (map (rule: "${rule.protocol}:${toString rule.port}") rules))
          == lib.length rules;
        message = "hostIngress permits one policy per protocol/port";
      }
      {
        assertion =
          config.networking.firewall.enable
          && config.networking.firewall.backend == "iptables"
          && !config.networking.nftables.enable;
        message = "hostIngress currently requires the enabled iptables firewall backend";
      }
    ];
    networking.firewall = {
      extraCommands = lib.mkBefore guards.extraCommands;
      extraStopCommands = lib.mkBefore guards.extraStopCommands;
    };
    systemd.services = lib.genAttrs services (_: {
      requires = [ "firewall.service" ];
      after = [ "firewall.service" ];
      partOf = [ "firewall.service" ];
    });
  };
}
