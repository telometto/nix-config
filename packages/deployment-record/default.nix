{
  python3,
  writeShellApplication,
  runCommand,
  symlinkJoin,
  gitMinimal,
}:
let
  python = python3.withPackages (
    p: with p; [
      jsonschema
      rfc3339-validator
    ]
  );
  # Keep imported modules beside the executable: Python resolves script
  # symlinks before constructing sys.path, so individual linkFarm entries lose
  # sibling imports when the packaged preparation command runs.
  source = runCommand "deployment-record-source" { } ''
    mkdir -p "$out"
    cp ${./deployment_record.py} "$out/deployment_record.py"
    cp ${./prepare.py} "$out/prepare.py"
    cp ${../../lib/deployment-record.schema.json} "$out/deployment-record.schema.json"
  '';
in
symlinkJoin {
  name = "deployment-record-tools";
  paths = [
    (writeShellApplication {
      name = "deployment-record";
      runtimeInputs = [ python ];
      text = ''exec python -B ${source}/deployment_record.py "$@"'';
    })
    (writeShellApplication {
      name = "deployment-prepare";
      runtimeInputs = [
        python
        gitMinimal
      ];
      text = ''exec python -B ${source}/prepare.py "$@"'';
    })
  ];
  meta = {
    description = "Prepare and validate redacted deployment provenance without target access";
    mainProgram = "deployment-record";
  };
}
