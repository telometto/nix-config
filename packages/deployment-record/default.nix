{
  python3,
  writeShellApplication,
  linkFarm,
}:
let
  python = python3.withPackages (p: [
    p.jsonschema
    p.rfc3339-validator
  ]);
  source = linkFarm "deployment-record-source" [
    {
      name = "deployment_record.py";
      path = ./deployment_record.py;
    }
    {
      name = "deployment-record.schema.json";
      path = ../../lib/deployment-record.schema.json;
    }
  ];
in
writeShellApplication {
  name = "deployment-record";
  runtimeInputs = [ python ];
  text = ''exec python ${source}/deployment_record.py "$@"'';
  meta.description = "Validate versioned, redacted deployment provenance records";
}
