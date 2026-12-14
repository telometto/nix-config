{
  pkgs,
  unpackerr ? pkgs.callPackage ../packages/unpackerr { },
}:
pkgs.testers.runNixOSTest {
  name = "unpackerr-permissions";
  nodes.machine = { };
  testScript = ''
    machine.start()
    machine.wait_for_unit("multi-user.target")
    machine.succeed("${pkgs.python3}/bin/python3 ${./unpackerr_permissions_test.py} ${pkgs.lib.getExe unpackerr}")
  '';
}
