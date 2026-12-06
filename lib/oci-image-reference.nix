# Share the canonical receipt grammar with Nix image option types.
# Keep the pattern compatible with both JSON Schema and POSIX regex syntax.
(builtins.fromJSON (builtins.readFile ./deployment-record.schema.json))
."$defs".imageReference.pattern
