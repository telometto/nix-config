{ blizzard, pkgs }:
let
  inherit (pkgs) lib;
  cfg = blizzard.config;
  token = cfg.sops.secrets."scrutiny/token";
  tokenEnvironment = cfg.sops.templates."scrutiny-environment";
  scrutinyService = cfg.systemd.services.scrutiny;
  disabled = blizzard.extendModules {
    modules = [
      {
        sys.services.scrutiny.enable = lib.mkForce false;
      }
    ];
  };
  missingToken = blizzard.extendModules {
    modules = [
      {
        sys.secrets.scrutinyTokenEnvironmentFile = lib.mkForce null;
      }
    ];
  };
in
assert cfg.sys.secrets.scrutinyTokenFile == token.path;
assert cfg.sys.secrets.scrutinyTokenEnvironmentFile == tokenEnvironment.path;
assert token.mode == "0400";
assert token.owner == "root";
assert tokenEnvironment.mode == "0400";
assert tokenEnvironment.owner == "root";
assert lib.elem "scrutiny.service" token.restartUnits;
assert cfg.services.scrutiny.settings.web.influxdb.host == "127.0.0.1";
assert
  cfg.services.scrutiny.collector.settings.api.endpoint
  == "http://127.0.0.1:${toString cfg.sys.services.scrutiny.port}";
assert scrutinyService.serviceConfig.EnvironmentFile == [ tokenEnvironment.path ];
assert lib.elem "sops-install-secrets.service" scrutinyService.requires;
assert lib.elem "sops-install-secrets.service" scrutinyService.after;
assert cfg.services.scrutiny.settings.web.influxdb.token == null;
assert !(disabled.config.sops.secrets ? "scrutiny/token");
assert !(disabled.config.sops.templates ? "scrutiny-environment");
assert lib.hasInfix "SCRUTINY_WEB_INFLUXDB_TOKEN=" tokenEnvironment.content;
assert lib.any (
  assertion:
  !assertion.assertion
  && assertion.message == "sys.services.scrutiny requires sys.secrets.scrutinyTokenEnvironmentFile."
) missingToken.config.assertions;
pkgs.runCommand "scrutiny-tests" { nativeBuildInputs = [ pkgs.gnugrep ]; } ''
  printf '%s\n' ${lib.escapeShellArg tokenEnvironment.content} | grep -Fq 'SCRUTINY_WEB_INFLUXDB_TOKEN='
  touch "$out"
''
