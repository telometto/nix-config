# Tags are review metadata. Runtime references always use manifest digests.
builtins.mapAttrs (_: pin: "${pin.repository}@${pin.digest}") (
  builtins.fromJSON (builtins.readFile ./oci-images.json)
)
