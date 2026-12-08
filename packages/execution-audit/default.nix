{ python3, writeShellApplication }:
writeShellApplication {
  name = "execution-audit";
  text = ''exec ${python3}/bin/python3 -B ${./audit.py} "$@"'';
}
