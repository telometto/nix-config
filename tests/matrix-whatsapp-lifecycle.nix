# Public synthetic systemd transaction test. No SOPS input or WhatsApp login.
{ pkgs }:
let
  inherit (pkgs) lib;
  realBridge = pkgs.mautrix-whatsapp.override { withGoolm = true; };
  fixtureBridge = pkgs.writeShellScriptBin "mautrix-whatsapp" ''
    set -euo pipefail
    case " $* " in
      *" --generate-registration "*) exec ${realBridge}/bin/mautrix-whatsapp "$@" ;;
    esac
    test -s /run/matrix-whatsapp-registration/current/config.yaml
    ${pkgs.postgresql_17}/bin/psql -h 127.0.0.1 -U mautrix-whatsapp -d mautrix-whatsapp -v ON_ERROR_STOP=1 -tAc 'SELECT 1' >/dev/null
    printf 'started\n' >> /var/lib/mautrix-whatsapp/lifecycle-fixture
    touch "/var/lib/mautrix-whatsapp/ready-$INVOCATION_ID"
    exec ${pkgs.coreutils}/bin/sleep infinity
  '';
in
pkgs.testers.runNixOSTest {
  name = "matrix-whatsapp-lifecycle";
  nodes.machine = { config, lib, ... }: {
    imports = [ ../vms/matrix-whatsapp.nix ];
    config._module.args.VARS.domains.public = "example.test";
    options = {
      microvm.volumes = lib.mkOption {
        type = lib.types.listOf lib.types.attrs;
        default = [ ];
      };
      sops = {
        placeholder = lib.mkOption { type = lib.types.attrsOf lib.types.str; };
        secrets = lib.mkOption {
          default = { };
          type = lib.types.attrsOf (
            lib.types.submodule (
              { name, ... }: {
                options = {
                  path = lib.mkOption {
                    type = lib.types.str;
                    default = "/run/synthetic-secrets/${name}";
                  };
                  mode = lib.mkOption {
                    type = lib.types.str;
                    default = "0400";
                  };
                  owner = lib.mkOption {
                    type = lib.types.str;
                    default = "root";
                  };
                  group = lib.mkOption {
                    type = lib.types.str;
                    default = "root";
                  };
                  restartUnits = lib.mkOption {
                    type = lib.types.listOf lib.types.str;
                    default = [ ];
                  };
                };
              }
            )
          );
        };
        templates = lib.mkOption {
          default = { };
          type = lib.types.attrsOf (
            lib.types.submodule (
              { name, ... }: {
                options = {
                  path = lib.mkOption {
                    type = lib.types.str;
                    default = "/run/synthetic-secrets/${name}";
                  };
                  content = lib.mkOption { type = lib.types.lines; };
                  mode = lib.mkOption {
                    type = lib.types.str;
                    default = "0400";
                  };
                  owner = lib.mkOption {
                    type = lib.types.str;
                    default = "root";
                  };
                  group = lib.mkOption {
                    type = lib.types.str;
                    default = "root";
                  };
                };
              }
            )
          );
        };
      };
    };
    config = {
      virtualisation.memorySize = 2048;
      system.stateVersion = "26.11";
      services = {
        mautrix-whatsapp = {
          enable = true;
          package = lib.mkForce fixtureBridge;
        };
        postgresql = {
          enable = true;
          package = pkgs.postgresql_17;
          enableTCPIP = true;
        };
      };
      users = {
        groups.matrix-synapse = { };
        users.matrix-synapse = {
          isSystemUser = true;
          group = "matrix-synapse";
        };
      };
      sops.placeholder = lib.mapAttrs (
        name: _:
        if name == "matrix-whatsapp/database_password" then
          "synthetic-first-database-password"
        else
          builtins.hashString "sha256" "synthetic-${name}"
      ) config.sops.secrets;
      systemd.services = {
        sops-install-secrets = {
          description = "Install public synthetic credentials inside disposable VM only";
          wantedBy = [ "multi-user.target" ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
          };
          script = lib.concatStringsSep "\n" (
            lib.mapAttrsToList (name: secret: ''
              install -D -o ${lib.escapeShellArg secret.owner} -g ${lib.escapeShellArg secret.group} -m ${lib.escapeShellArg secret.mode} \
                ${
                  pkgs.writeText "synthetic-secret" config.sops.placeholder.${name}
                } ${lib.escapeShellArg secret.path}
            '') config.sops.secrets
            ++ lib.mapAttrsToList (_: template: ''
              install -D -o ${lib.escapeShellArg template.owner} -g ${lib.escapeShellArg template.group} -m ${lib.escapeShellArg template.mode} \
                ${pkgs.writeText "synthetic-environment" template.content} ${lib.escapeShellArg template.path}
            '') config.sops.templates
          );
        };
        matrix-synapse = {
          description = "Synthetic registration consumer; not a Matrix protocol server";
          serviceConfig = {
            Type = "simple";
            User = "matrix-synapse";
          };
          script = ''
            test -r /run/matrix-whatsapp-registration/current/whatsapp-registration.yaml
            exec ${pkgs.coreutils}/bin/sleep infinity
          '';
        };
        mautrix-whatsapp.path = lib.mkForce [ pkgs.coreutils ];
      };
      environment.systemPackages = [ pkgs.postgresql_17 ];
    };
  };
  testScript = ''
    start_all()
    units = ["postgresql", "mautrix-whatsapp-db-init", "mautrix-whatsapp-registration", "matrix-synapse", "mautrix-whatsapp"]

    def healthy():
        # Boot reconciliation restarts an already-active stack. Wait for that
        # transaction before sampling participants and their ready invocation.
        machine.wait_for_unit("mautrix-whatsapp-stack-reconcile.service")
        for unit in units:
            machine.wait_for_unit(unit + ".service")
        machine.wait_for_unit("mautrix-whatsapp-stack.target")
        invocation = machine.succeed("systemctl show --property=InvocationID --value mautrix-whatsapp.service").strip()
        assert invocation
        machine.wait_until_succeeds("test -f /var/lib/mautrix-whatsapp/ready-" + invocation)

    def next_scenario():
        # Each fault is independent. Successful starts also count toward the
        # native limit; do not carry a previous scenario's rapid rotations into
        # the next one or weaken the production rate limits in this fixture.
        participants = units + ["mautrix-whatsapp-stack-reconcile"]
        machine.succeed("systemctl reset-failed " + " ".join(unit + ".service" for unit in participants))

    with subtest("first boot and actual registration permissions"):
        healthy()
        machine.succeed("runuser -u matrix-synapse -- test -r /run/matrix-whatsapp-registration/current/whatsapp-registration.yaml")
        machine.fail("runuser -u matrix-synapse -- test -r /run/matrix-whatsapp-registration/current/config.yaml")
        machine.fail("runuser -u matrix-synapse -- test -r /run/synthetic-secrets/matrix-whatsapp-environment")
        machine.succeed("runuser -u postgres -- psql -d mautrix-whatsapp -v ON_ERROR_STOP=1 -c 'CREATE TABLE lifecycle_fixture (value integer); INSERT INTO lifecycle_fixture VALUES (42);'")

    with subtest("missing environment fails closed before both consumers"):
        next_scenario()
        machine.succeed("systemctl stop mautrix-whatsapp-stack.target")
        machine.succeed("rm /run/synthetic-secrets/matrix-whatsapp-environment")
        machine.fail("systemctl start mautrix-whatsapp-stack.target")
        machine.fail("systemctl is-active --quiet matrix-synapse.service")
        machine.fail("systemctl is-active --quiet mautrix-whatsapp.service")
        machine.succeed("systemctl restart sops-install-secrets.service; systemctl reset-failed; systemctl restart mautrix-whatsapp-stack-reconcile.service")
        healthy()

    with subtest("bad database credentials cannot publish fixture readiness"):
        next_scenario()
        count = machine.succeed("wc -l < /var/lib/mautrix-whatsapp/lifecycle-fixture").strip()
        machine.succeed("sed -i s/synthetic-first-database-password/synthetic-invalid-database-password/ /run/synthetic-secrets/matrix-whatsapp-environment; chown mautrix-whatsapp:mautrix-whatsapp /run/synthetic-secrets/matrix-whatsapp-environment; chmod 0400 /run/synthetic-secrets/matrix-whatsapp-environment")
        machine.succeed("systemctl restart mautrix-whatsapp.service")
        machine.wait_until_succeeds("systemctl show --property=Result --value mautrix-whatsapp.service | grep -qx exit-code")
        machine.succeed("systemctl stop mautrix-whatsapp.service")
        assert machine.succeed("wc -l < /var/lib/mautrix-whatsapp/lifecycle-fixture").strip() == count
        machine.succeed("sed -i s/synthetic-invalid-database-password/synthetic-first-database-password/ /run/synthetic-secrets/matrix-whatsapp-environment; chown mautrix-whatsapp:mautrix-whatsapp /run/synthetic-secrets/matrix-whatsapp-environment; chmod 0400 /run/synthetic-secrets/matrix-whatsapp-environment")
        machine.succeed("systemctl restart mautrix-whatsapp-stack-reconcile.service")
        healthy()

    with subtest("coordinated password and registration rotation"):
        next_scenario()
        previous = machine.succeed("sha256sum /run/matrix-whatsapp-registration/current/whatsapp-registration.yaml").split()[0]
        machine.succeed("printf '%s' synthetic-rotated-database-password > /run/synthetic-secrets/matrix-whatsapp/database_password")
        machine.succeed("sed -i s/synthetic-first-database-password/synthetic-rotated-database-password/ /run/synthetic-secrets/matrix-whatsapp-environment; chown mautrix-whatsapp:mautrix-whatsapp /run/synthetic-secrets/matrix-whatsapp-environment; chmod 0400 /run/synthetic-secrets/matrix-whatsapp-environment")
        machine.succeed("systemctl restart mautrix-whatsapp-stack-reconcile.service")
        healthy()
        current = machine.succeed("sha256sum /run/matrix-whatsapp-registration/current/whatsapp-registration.yaml").split()[0]
        assert current != previous, "registration must be regenerated before consumers restart"
        machine.fail("PGPASSWORD=synthetic-first-database-password psql -h 127.0.0.1 -U mautrix-whatsapp -d mautrix-whatsapp -tAc 'SELECT 1'")
        machine.succeed("PGPASSWORD=synthetic-rotated-database-password psql -h 127.0.0.1 -U mautrix-whatsapp -d mautrix-whatsapp -tAc 'SELECT 1'")

    with subtest("PostgreSQL restart re-enters all gates"):
        next_scenario()
        previous = machine.succeed("sha256sum /run/matrix-whatsapp-registration/current/whatsapp-registration.yaml").split()[0]
        machine.succeed("systemctl restart postgresql.service")
        healthy()
        assert machine.succeed("sha256sum /run/matrix-whatsapp-registration/current/whatsapp-registration.yaml").split()[0] != previous

    with subtest("PostgreSQL crash and actual automatic recovery"):
        next_scenario()
        previous_pid = machine.succeed("systemctl show --property=MainPID --value postgresql.service").strip()
        previous_registration = machine.succeed("sha256sum /run/matrix-whatsapp-registration/current/whatsapp-registration.yaml").split()[0]
        machine.succeed("systemctl kill --signal=KILL --kill-whom=main postgresql.service")
        machine.wait_until_succeeds("test $(systemctl show --property=MainPID --value postgresql.service) -gt 0 && test $(systemctl show --property=MainPID --value postgresql.service) != " + previous_pid)
        healthy()
        current_registration = machine.succeed("sha256sum /run/matrix-whatsapp-registration/current/whatsapp-registration.yaml").split()[0]
        assert current_registration != previous_registration, "crash recovery must rerun registration gates"

    with subtest("guest reboot preserves database and bridge-owned state"):
        machine.succeed("test -s /var/lib/mautrix-whatsapp/lifecycle-fixture")
        machine.succeed("touch /var/lib/mautrix-whatsapp/persistence-fixture")
        machine.shutdown()
        machine.start()
        healthy()
        machine.succeed("test -f /var/lib/mautrix-whatsapp/persistence-fixture")
        assert machine.succeed("runuser -u postgres -- psql -d mautrix-whatsapp -tAc 'SELECT value FROM lifecycle_fixture'").strip() == "42"
  '';
}
