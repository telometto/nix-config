# The same public physical-host names drive flake outputs and credential-free CI.
{
  physicalHosts,
  mkHost,
  microvmConfigurations ? { },
}:
let
  validNames =
    builtins.isList physicalHosts
    && physicalHosts != [ ]
    && builtins.all (
      host: builtins.isString host && builtins.match "[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?" host != null
    ) physicalHosts;
  hostConfigurations = builtins.listToAttrs (
    map (name: {
      inherit name;
      value = mkHost name [ ];
    }) physicalHosts
  );
  collisions = builtins.filter (name: builtins.hasAttr name microvmConfigurations) physicalHosts;
in
if !validNames then
  throw "Physical-host inventory must be a nonempty list of lowercase DNS labels of 1–63 characters"
else if
  builtins.length physicalHosts != builtins.length (builtins.attrNames hostConfigurations)
then
  throw "Physical-host inventory must not contain duplicates"
else if collisions != [ ] then
  throw "Physical hosts must not shadow MicroVM outputs: ${builtins.concatStringsSep ", " collisions}"
else
  hostConfigurations // microvmConfigurations
