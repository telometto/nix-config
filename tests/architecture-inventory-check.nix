{ pkgs }:
let
  cases = import ./architecture-inventory.nix;
  sources = pkgs.linkFarm "host-workflow-fixtures" [
    {
      name = ".github/scripts/discover_hosts.py";
      path = ../.github/scripts/discover_hosts.py;
    }
    {
      name = "lib/physical-hosts.json";
      path = ../lib/physical-hosts.json;
    }
    {
      name = ".github/workflows/validate-config.yml";
      path = ../.github/workflows/validate-config.yml;
    }
    {
      name = ".github/workflows/health-check.yml";
      path = ../.github/workflows/health-check.yml;
    }
    {
      name = ".github/workflows/compliance-check.yml";
      path = ../.github/workflows/compliance-check.yml;
    }
    {
      name = ".github/workflows/change-impact-analysis.yml";
      path = ../.github/workflows/change-impact-analysis.yml;
    }
  ];
in
assert builtins.all (passed: passed) (builtins.attrValues cases);
pkgs.runCommand "architecture-inventory-tests"
  {
    nativeBuildInputs = [
      (pkgs.python3.withPackages (ps: [ ps.pyyaml ]))
      pkgs.bash
      pkgs.gitMinimal
      pkgs.coreutils
      pkgs.gnused
      pkgs.gnugrep
    ];
    INVENTORY_SOURCE = sources;
    passthru = { inherit cases; };
  }
  ''
    python3 -B ${./host_workflows.py} -v
    touch "$out"
  ''
