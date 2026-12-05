{
  lib,
  pkgs,
  name,
  variable,
  source,
  group,
  requiredBy,
}:
let
  directory = "${name}-secret-environment";
  path = "/run/${directory}/environment";
in
{
  inherit path;
  service = {
    description = "Render ${name} runtime secret environment";
    inherit requiredBy;
    # Management and exporter commands must retain this file when app units stop.
    partOf = [ ];
    before = requiredBy;
    after = [ "sops-install-secrets.service" ];
    requires = [ "sops-install-secrets.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      User = "root";
      Group = group;
      RuntimeDirectory = directory;
      RuntimeDirectoryMode = "0750";
      RuntimeDirectoryPreserve = true;
      UMask = "0077";
    };
    script = ''
      ${lib.getExe pkgs.python3} ${./runtime-secret-environment.py} ${
        lib.escapeShellArgs [
          variable
          (if source == null then "" else source)
          path
        ]
      }
    '';
  };
}
