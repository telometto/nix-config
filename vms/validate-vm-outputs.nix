# FlareSolverr is embedded in Prowlarr: its allocation intentionally has no VM output.
registry: outputs:
let
  expected = map (name: "${name}-vm") (
    builtins.filter (name: name != "flaresolverr") (builtins.attrNames registry)
  );
  missing = builtins.filter (name: !(builtins.hasAttr name outputs)) expected;
  unexpected = builtins.filter (name: !(builtins.elem name expected)) (builtins.attrNames outputs);
in
if !(registry ? flaresolverr) then
  throw "MicroVM registry must retain the embedded FlareSolverr reservation"
else if missing != [ ] || unexpected != [ ] then
  throw "MicroVM registry/output mismatch: missing outputs [${builtins.concatStringsSep ", " missing}]; unregistered or reserved outputs [${builtins.concatStringsSep ", " unexpected}]"
else
  outputs
