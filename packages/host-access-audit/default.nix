{ python3, writeShellApplication }:
writeShellApplication {
  name = "host-access-audit";
  text = ''exec ${python3}/bin/python3 -B ${./audit.py} "$@"'';
}
