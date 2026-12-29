# Standalone public fixture. No private input, activation or real user data.
let
  lock = builtins.fromJSON (builtins.readFile ../flake.lock);
  nixpkgs = builtins.fetchTree lock.nodes.${lock.nodes.${lock.root}.inputs.nixpkgs}.locked;
  evaluate =
    extra:
    (import "${nixpkgs}/nixos" {
      system = "x86_64-linux";
      configuration = {
        imports = [
          ../modules/desktop/base.nix
          ../modules/desktop/flavors/kde.nix
          ../hosts/snowfall/guest
          extra
        ];
        sys.desktop.flavor = "kde";
        users = {
          mutableUsers = false;
          users.zeno.isNormalUser = true;
          users.fixture = {
            isNormalUser = true;
            extraGroups = [ "wheel" ];
            openssh.authorizedKeys.keys = [ "fixture" ];
          };
        };
        services = {
          tailscale.enable = true;
          resolved.enable = true;
          openssh.enable = true;
          openssh.settings.DenyUsers = [ "sandfly" ];
        };
        boot.loader.grub.enable = false;
        fileSystems."/" = {
          device = "none";
          fsType = "tmpfs";
        };
        fileSystems."/run/media/zeno/personal" = {
          device = "/dev/test";
          fsType = "btrfs";
        };
        system.stateVersion = "26.05";
      };
    }).config;
  enabled = evaluate {
    sys.users.guest = {
      homeMiB = 32;
      tmpMiB = 8;
      gamesMiB = 48;
    };
  };
  sddm = evaluate {
    services.displayManager.sddm = {
      enable = true;
      wayland.enable = true;
    };
  };
  disabled = evaluate { sys.users.guest.enable = false; };
  guest = enabled.users.users.guest;
  guard = enabled.systemd.services.snowfall-guest;
  seed = enabled.systemd.services.snowfall-guest-seed;
  visit = enabled.systemd.services.snowfall-guest-visit;
  notice = enabled.systemd.user.services.snowfall-guest-notice;
  reset = enabled.systemd.services.snowfall-guest-reset;
  purge = disabled.systemd.services.snowfall-guest-purge;
  fixtureReset = service: {
    inherit (service) script serviceConfig wantedBy;
    unitConfig = { inherit (service.unitConfig) RequiresMountsFor ConditionPathExists; };
    startLimitIntervalSec = 0;
    path = [ probe ] ++ service.path;
  };
  manager = enabled.systemd.services."user@1666";
  login = enabled.security.pam.services.plasmalogin.rules;
  pkgs = import nixpkgs { system = "x86_64-linux"; };
  # Pause the root PAM client on either side of session admission, before
  # there is a guest process for the guard's process check to find.
  pamRule = rule: {
    inherit (rule)
      order
      control
      modulePath
      args
      ;
  };
  pause = phase: order: {
    inherit order;
    control = "requisite";
    modulePath = "${pkgs.pam}/lib/security/pam_exec.so";
    args = [
      (toString (
        pkgs.writeShellScript "pause-${phase}" ''
          if test "$PAM_TYPE" = open_session && test -f /run/pause-${phase}; then
            ${pkgs.coreutils}/bin/touch /run/paused-${phase}
            while test -f /run/pause-${phase}; do ${pkgs.coreutils}/bin/sleep 0.1; done
          fi
        ''
      ))
    ];
  };
  # Exercise real process lookup unless a test selects a status for this user.
  probe = pkgs.writeShellScriptBin "pgrep" ''
    # The rollback process check runs after both ACLs have been installed.
    if test -f /run/edit-acls; then
      ${pkgs.acl}/bin/setfacl -n -x u:1234 -m u:4321:r-x /run/media/zeno
      ${pkgs.acl}/bin/setfacl -n -m g:4321:r-- /mnt
    fi
    if test "$1" = -u && test -f "/run/pgrep-$2"; then
      read -r status < "/run/pgrep-$2"
      exit "$status"
    fi
    exec ${pkgs.procps}/bin/pgrep "$@"
  '';
  runtime = pkgs.testers.runNixOSTest {
    name = "snowfall-guest-guard";
    nodes.machine = {
      nix.enable = true;
      nix.settings.allowed-users = enabled.nix.settings.allowed-users;
      services.dbus.packages = [
        pkgs.bluez
      ]
      ++ builtins.filter (p: (p.name or "") == "snowfall-guest-bluez") enabled.services.dbus.packages;
      services.tailscale = {
        enable = true;
        disableTaildrop = true;
        disableUpstreamLogging = true;
      };
      virtualisation = {
        writableStore = true;
        emptyDiskImages = [ 256 ];
        fileSystems."/run/media/zeno/personal" = {
          fsType = "btrfs";
          device = "/dev/vdb";
          autoFormat = true;
          options = [ "X-mount.mkdir" ];
        };
      };
      users = {
        groups.guest-seed = { };
        groups.guest.gid = enabled.users.groups.guest.gid;
        users = {
          zeno.isNormalUser = true;
          guest-seed = {
            inherit (enabled.users.users.guest-seed)
              group
              isSystemUser
              shell
              hashedPassword
              ;
          };
          guest = {
            inherit (guest)
              uid
              group
              isNormalUser
              home
              createHome
              hashedPassword
              linger
              ;
          };
        };
      };
      security.polkit = {
        enable = true;
        inherit (enabled.security.polkit) extraConfig;
      };
      security.pam.services = {
        systemd-user.rules.session.snowfall-guest = pamRule enabled.security.pam.services.systemd-user.rules.session.snowfall-guest;
        plasmalogin.text = enabled.security.pam.services.plasmalogin.text;
        sddm.text = sddm.security.pam.services.sddm.text;
        kde.text = enabled.security.pam.services.kde.text;
        guest-desktop = {
          useDefaultRules = false;
          rules = {
            auth.login = {
              order = 100;
              control = "include";
              modulePath = "plasmalogin";
            };
            account.login = {
              order = 100;
              control = "include";
              modulePath = "plasmalogin";
            };
            session.login = {
              order = 100;
              control = "include";
              modulePath = "plasmalogin";
            };
            session.after = pause "after" 200;
          };
        };
        guest-test = {
          useDefaultRules = false;
          rules = {
            auth.snowfall-guest = pamRule login.auth.snowfall-guest;
            session = {
              before = pause "before" 8000;
              snowfall-guest = pamRule login.session.snowfall-guest;
              after = pause "after" 9500;
            };
          };
        };
      };
      environment.systemPackages = with pkgs; [
        acl
        diffutils
        nftables
        util-linux
      ];
      systemd.services = {
        snowfall-guest-reset = fixtureReset reset;
        # This VM combines two mutually exclusive configurations. Complete the
        # disabled boot cleanup before exercising the enabled stale linger case.
        snowfall-guest-purge = fixtureReset purge // {
          before = [ "user-runtime-dir@1666.service" ];
        };
        tailscaled.serviceConfig.ExecStartPre =
          enabled.systemd.services.tailscaled.serviceConfig.ExecStartPre;
        "user@1666" = {
          inherit (manager)
            overrideStrategy
            requires
            requisite
            partOf
            after
            ;
        };
        # Exercise the evaluated guard without starting the graphical desktop.
        snowfall-guest = {
          inherit (guard)
            script
            preStop
            before
            after
            ;
          unitConfig.RequiresMountsFor = guard.unitConfig.RequiresMountsFor;
          startLimitIntervalSec = 0;
          path = [ probe ] ++ guard.path;
          serviceConfig = {
            inherit (guard.serviceConfig)
              Type
              RemainAfterExit
              RuntimeDirectory
              StateDirectory
              ;
          };
        };
        snowfall-guest-visit = {
          inherit (visit)
            requisite
            after
            path
            script
            ;
          serviceConfig = {
            inherit (visit.serviceConfig)
              Type
              NotifyAccess
              RuntimeDirectory
              RuntimeDirectoryMode
              PrivateMounts
              UMask
              ;
          };
        };
        snowfall-guest-seed = {
          inherit (seed) requires after serviceConfig;
          startLimitIntervalSec = 0;
          path = [ probe ] ++ seed.path;
        };
      };
    };
    testScript = ''
      machine.wait_for_unit("multi-user.target")
      machine.wait_for_unit("polkit.service")
      # Use BlueZ's real system bus policy with a stand-in for the hardware daemon.
      machine.succeed("systemd-run --unit=bluez-test ${pkgs.dbus}/bin/dbus-test-tool echo --system --name=org.bluez")
      bluez = "busctl --system call org.bluez / org.freedesktop.DBus.Peer Ping"
      machine.wait_until_succeeds(f"runuser -u zeno -- {bluez}", timeout=10)
      machine.fail(f"runuser -u guest -- {bluez}")
      check_linger = 'pkcheck --action-id org.freedesktop.login1.set-self-linger --process $$'
      machine.succeed(f"runuser -u zeno -- sh -c '{check_linger}'")
      machine.fail(f"runuser -u guest -- sh -c '{check_linger}'", "runuser -u guest -- loginctl enable-linger")
      machine.succeed("test ! -e /var/lib/systemd/linger/guest")
      base = "/run/media/zeno/personal/.snowfall-guest"
      source = f"{base}/SeedLibrary"
      target = "/srv/guest-seed"
      marker = "/run/snowfall-guest/allowed"
      start = "systemctl start snowfall-guest.service"
      reset = "systemctl start snowfall-guest-reset.service"
      record = "/var/lib/snowfall-guest/profile.id"
      purge = "systemctl start snowfall-guest-purge.service"
      table = "nft -n list table inet snowfall_guest"
      acl = "getfacl -cpn /mnt /run/media/zeno"
      machine.succeed(
          "install -d -m 0700 /mnt /tmp/control",
          "install -d -m 0700 /home/zeno",
          f"install -d -m 0700 {base} {source}",
      )
      machine.succeed("setfacl -m g::rwx,u:1234:rwx,u:${toString guest.uid}:rw-,m::r-x /run/media/zeno")
      original = machine.succeed(acl)
      plain = machine.succeed("getfacl -cpn /mnt")
      assert original.count("mask::") == 1

      # Ownership mismatch must leave the machine untouched.
      machine.fail(start)
      machine.fail("systemctl start user@1666.service", "systemctl is-active user@1666.service")
      machine.succeed(f"test ! -f {marker}")
      machine.fail(f"mountpoint -q {target}", table)
      assert machine.succeed(acl) == original
      machine.succeed(f"chown guest-seed:guest-seed {source}")
      # Force failure publishing the marker after installing all protections.
      machine.succeed(f"mkdir -p {marker}", "touch /run/edit-acls")
      machine.fail(start)
      machine.succeed(f"test ! -f {marker}", "rm /run/edit-acls")
      machine.fail(f"mountpoint -q {target}", table)
      # Undo only the independent edits. Guest and the existing mask must match.
      after_failure = machine.succeed(acl)
      machine.succeed(
          "setfacl -n -x u:4321 -m u:1234:rwx /run/media/zeno",
          "setfacl -n -x g:4321,m /mnt",
          f"if test -d {marker}; then rmdir {marker}; fi",
      )
      assert "user:4321:r-x" in after_failure and "user:1234:" not in after_failure
      assert "group:4321:r--" in after_failure and "mask::---" in after_failure
      assert machine.succeed(acl) == original
      machine.succeed(start, f"grep -Fx guest {marker}", f"mountpoint -q {target}", f"test {source} -ef {target}")
      # Check the daemon protocols as ordinary users, independently of skuid.
      ping = "nix --extra-experimental-features nix-command store info --store daemon"
      machine.succeed(f"runuser -u zeno -- {ping}")
      machine.fail(f"runuser -u guest -- {ping}")
      local_api = "curl -fsS --unix-socket /run/tailscale/tailscaled.sock http://local-tailscaled.sock/localapi/v0/status >/dev/null"
      for action in ("start", "restart"):
          machine.succeed(f"systemctl {action} tailscaled")
          machine.wait_until_succeeds(f"runuser -u zeno -- {local_api}", timeout=20)
          machine.fail(f"runuser -u guest -- {local_api}")
      for service in ("plasmalogin", "sddm"):
          machine.succeed(f"${pkgs.pamtester}/bin/pamtester {service} guest authenticate acct_mgmt")
      machine.fail("systemctl start user@1666.service")
      machine.succeed("systemctl stop user-runtime-dir@1666.service")
      unlock = "runuser -u guest -- ${pkgs.pamtester}/bin/pamtester kde guest authenticate </dev/null"
      machine.succeed(unlock)
      machine.fail("${pkgs.pamtester}/bin/pamtester kde zeno authenticate </dev/null")
      machine.succeed("${pkgs.pamtester}/bin/pamtester plasmalogin guest authenticate acct_mgmt open_session close_session")
      machine.wait_until_fails("pgrep -u guest", timeout=20)
      machine.wait_until_succeeds("test ! -e /run/user/1666", timeout=25)
      assert machine.succeed(acl).count("user:${toString guest.uid}:---") == 2
      rules = machine.succeed(table)
      assert "meta skuid ${toString guest.uid} jump guest" in rules
      # Both ports have real listeners. Only Guest's ordinary connection should fail.
      for port in (27060, 28080):
          machine.succeed(f"systemd-run --unit=listen-{port} ${pkgs.netcat}/bin/nc -dlk 127.0.0.1 {port}")
          machine.wait_for_open_port(port, addr="127.0.0.1")

      # A peer in a separate network namespace cannot match fib type local.
      # The TEST-NET peer is outside the private ranges, so only oifname
      # can block it. Both endpoints must work when the guest chain is empty.
      machine.succeed("ip netns add peer")
      peers = {"lan": "10.88.0", "tailscale-test": "192.0.2"}
      for dev, subnet in peers.items():
          machine.succeed(
              f"ip link add {dev} type veth peer name remote netns peer",
              f"ip addr add {subnet}.1/24 dev {dev}",
              f"ip link set {dev} up",
              f"ip -n peer link set remote name {dev}",
              f"ip -n peer addr add {subnet}.2/24 dev {dev}",
              f"ip -n peer link set {dev} up",
          )
      machine.succeed("systemd-run --unit=peer ip netns exec peer ${pkgs.netcat}/bin/nc -dlk 0.0.0.0 28080")
      for subnet in peers.values():
          machine.wait_until_succeeds(f"runuser -u zeno -- nc -z -w 2 {subnet}.2 28080")

      def check_connections() -> None:
          connect = "nc -z -w 2 127.0.0.1"
          machine.succeed(f"runuser -u zeno -- {connect} 28080", f"runuser -u guest -- {connect} 27060")
          machine.fail(f"runuser -u guest -- {connect} 28080")
          for subnet in peers.values():
              machine.succeed(f"runuser -u zeno -- nc -z -w 2 {subnet}.2 28080")
              machine.fail(f"runuser -u guest -- nc -z -w 2 {subnet}.2 28080")

      check_connections()
      # The UID jump alone must not satisfy the denial check.
      machine.succeed("nft flush chain inet snowfall_guest guest", "runuser -u guest -- nc -z -w 2 127.0.0.1 28080")
      for subnet in peers.values():
          machine.succeed(f"runuser -u guest -- nc -z -w 2 {subnet}.2 28080")
      nft = "nft --define guest_uid=${toString guest.uid} -f"
      machine.succeed(f"{nft} ${../hosts/snowfall/guest/guest.nft}")
      assert machine.succeed(table) == rules
      check_connections()
      machine.succeed("echo 'invalid fixture' > /tmp/invalid.nft")
      machine.fail(f"{nft} /tmp/invalid.nft")
      assert machine.succeed(table) == rules
      stop = "systemctl stop snowfall-guest.service"
      protected = machine.succeed(acl)
      machine.succeed(stop)
      machine.fail(f"mountpoint -q {target}", table)
      assert machine.succeed(acl) == original
      machine.succeed("chmod 0755 /mnt /tmp/control")
      assert machine.succeed("getfacl -cpn /mnt") == machine.succeed("getfacl -cpn /tmp/control")
      machine.succeed("chmod 0700 /mnt")
      machine.succeed(start)
      assert machine.succeed(acl) == protected

      # A live session or an indeterminate lookup must retain every protection.
      guard_probe = "/run/pgrep-${toString guest.uid}"
      for status in (0, 2, 3, 1):
          machine.succeed(f"echo {status} > {guard_probe}", stop, f"test ! -e {marker}")
          if status == 1:
              machine.fail(f"mountpoint -q {target}", table)
              assert machine.succeed(acl) == original
          else:
              machine.succeed(f"mountpoint -q {target}")
              assert machine.succeed(table) == rules
              assert machine.succeed(acl) == protected
          machine.succeed(start)
          assert machine.succeed(acl) == protected
      machine.succeed(f"rm {guard_probe}")

      seed = "systemctl start snowfall-guest-seed.service"
      owner = "/run/media/zeno/personal/SteamLibrary/steamapps"
      apps = f"{target}/steamapps"
      game = "common/Fixture/game"
      manifest = "appmanifest_1.acf"
      machine.succeed(
          f"mkdir -p {owner}/common/Fixture",
          f"echo original > {owner}/{game}",
          f"""printf '%s\\n' '"AppState"' '{{' '"appid" "1"' '"installdir" "Fixture"' '"StateFlags" "4"' '}}' > {owner}/{manifest}""",
      )

      def check_resume() -> None:
          machine.wait_until_succeeds(f"grep -Fx guest {marker} && test ! -e /run/snowfall-guest/seeding")

      client = "${pkgs.pamtester}/bin/pamtester guest-test guest authenticate open_session close_session"
      machine.succeed(client)
      for phase in ("before", "after"):
          unit = f"admission-{phase}"
          machine.succeed(f"touch /run/pause-{phase}", f"systemd-run --unit={unit} --remain-after-exit {client}")
          machine.wait_until_succeeds(f"test -f /run/paused-{phase}", timeout=20)
          machine.fail("pgrep -u guest")
          if phase == "after":
              machine.fail(client, reset)
              machine.fail(seed)
              check_resume()
              machine.succeed(f"test ! -e {apps}")
          machine.succeed(stop, f"test ! -e {marker}")
          if phase == "before":
              machine.fail(table, f"mountpoint -q {target}")
              assert machine.succeed(acl) == original
          else:
              assert machine.succeed(table) == rules
              assert machine.succeed(acl) == protected
              machine.succeed(f"mountpoint -q {target}")
          machine.succeed(f"rm /run/pause-{phase}")
          expected = "failed" if phase == "before" else "exited"
          machine.wait_until_succeeds(f"systemctl show -p SubState --value {unit}.service | grep -x {expected}")
          machine.succeed(start)

      # A real guest session blocks even an otherwise valid copy.
      machine.succeed("systemd-run --unit=visitor --uid=guest --service-type=exec ${pkgs.coreutils}/bin/sleep infinity")
      machine.fail(seed)
      check_resume()
      machine.succeed("systemctl stop visitor", f"test ! -e {apps}")
      for user in ("guest", "zeno"):
          for status in (0, 2, 3):
              machine.succeed("systemctl reset-failed snowfall-guest-seed.service", f"echo {status} > /run/pgrep-{user}")
              machine.fail(seed)
              check_resume()
              machine.succeed(f"test ! -e {apps}", f"rm /run/pgrep-{user}")

      # Let the copier start but fail on a missing source installation.
      machine.succeed("systemctl reset-failed snowfall-guest-seed.service", f"mv {owner}/common/Fixture {owner}/common/Other")
      machine.fail(seed)
      check_resume()
      machine.succeed(f"test -d {apps}/common", f"test ! -e {apps}/{manifest}")
      machine.succeed(
          f"mv {owner}/common/Other {owner}/common/Fixture",
          "echo 1 > /run/pgrep-guest", "echo 1 > /run/pgrep-zeno",
          seed, "rm /run/pgrep-guest /run/pgrep-zeno",
          f"test -f {apps}/{manifest}", f"cmp {owner}/{game} {apps}/{game}",
          f"runuser -u guest-seed -- sh -c 'echo visitor > {apps}/{game}'",
          f"grep -Fx original {owner}/{game}", f"echo updated > {owner}/{game}",
          seed, f"grep -Fx visitor {apps}/{game}",
      )
      check_resume()
      machine.fail(f"runuser -u guest -- cat {apps}/{game}", "runuser -u guest -- ls /home/zeno",
                   f"runuser -u guest -- ls {base}", "runuser -u guest -- ls /mnt")
      machine.succeed("rm -f /run/paused-after")
      home = "/home/snowfall-guest"
      games = "/srv/guest-steam"
      play = "nsenter --mount=/run/snowfall-guest-visit/namespace runuser -u guest --"
      client = "${pkgs.pamtester}/bin/pamtester guest-desktop guest authenticate acct_mgmt open_session close_session"
      machine.fail("runuser -u guest -- systemctl --no-ask-password start snowfall-guest-reset.service")
      for number in (1, 2, 3):
          unit = f"visit-{number}"
          machine.succeed("touch /run/pause-after", f"systemd-run --unit={unit} --remain-after-exit {client}")
          machine.wait_until_succeeds("test -f /run/paused-after", timeout=20)
          machine.succeed("systemctl is-active user@1666.service")
          machine.succeed(f"{play} test ! -e /run/user/1666/last-visitor",
                          f"{play} touch /run/user/1666/last-visitor")
          machine.succeed(unlock, "${pkgs.pamtester}/bin/pamtester plasmalogin guest authenticate acct_mgmt",
                          f"{play} test ! -e /tmp/last-visitor")
          machine.fail(reset, "${pkgs.pamtester}/bin/pamtester guest-test guest authenticate open_session")
          if number == 2:
              machine.succeed(f"{play} test -f {home}/cookie", f"{play} grep -Fx modified {games}/steamapps/{game}")
          else:
              machine.succeed(f"{play} test ! -e {home}/cookie", f"{play} grep -Fx visitor {games}/steamapps/{game}")
          machine.succeed(f"{play} touch {home}/cookie /tmp/last-visitor",
                          f"{play} sh -c 'echo modified > {games}/steamapps/{game}'",
                          f"grep -Fx visitor {apps}/{game}")
          manager_pid = machine.succeed("systemctl show -p MainPID --value user@1666.service").strip()
          machine.succeed(f"test -f /proc/{manager_pid}/root{home}/cookie")
          for directory in (home, "/tmp", "/var/tmp", games):
              machine.succeed(f"{play} sh -c 'LC_ALL=C dd if=/dev/zero of={directory}/fill bs=1M count=64 2>&1 | grep -F \"No space left on device\"; status=$?; rm -f {directory}/fill; exit $status'")
          machine.succeed("rm /run/pause-after")
          machine.wait_until_succeeds(f"systemctl show -p SubState --value {unit}.service | grep -x exited", timeout=20)
          machine.succeed("rm /run/paused-after", "test ! -e /run/snowfall-guest-visit/namespace")
          machine.wait_until_succeeds("test ! -e /run/user/1666", timeout=25)
          machine.wait_until_fails("pgrep -u guest", timeout=20)
          if number == 2:
              machine.succeed(f"echo 2 > {guard_probe}")
              machine.fail(reset)
              machine.succeed(f"rm {guard_probe}", f"cp {record} /run/saved-id", f"echo unknown > {record}")
              machine.fail(reset)
              machine.succeed(f"test -f {base}/home.img", f"test -f {base}/games.img",
                              f"mv /run/saved-id {record}", f"mv {base}/games.img {base}/original.img",
                              f"ln -s original.img {base}/games.img")
              machine.fail(reset)
              machine.succeed(f"test -f {base}/home.img", f"test -L {base}/games.img",
                              f"mv -T {base}/original.img {base}/games.img")
              loop = machine.succeed(f"losetup --find --show {base}/games.img").strip()
              machine.fail(reset)
              machine.succeed(f"losetup -d {loop}", reset, f"test ! -e {record}",
                              f"test ! -e {base}/home.img", f"test ! -e {base}/games.img")
      machine.succeed(stop)
      assert machine.succeed(acl) == original

      # With no automatic guard startup, reboot clears kernel state but the
      # root disk retains /mnt's ACL after an indeterminate process check.
      machine.succeed(start, f"echo 2 > {guard_probe}", stop)
      retained = machine.succeed("getfacl -cpn /mnt")
      assert "user:${toString guest.uid}:---" in retained
      # Simulate a previous generation's linger state and force guard failure
      # even if logind races linger-users at boot.
      machine.succeed(f"chown root:root {source}", "touch /var/lib/systemd/linger/guest")
      machine.succeed(f"touch {base}/unmanaged", f"test -f {record}", f"test -f {base}/home.img", f"test -f {base}/games.img")
      machine.shutdown()
      machine.start()
      machine.wait_for_unit("multi-user.target")
      machine.succeed("test ! -e /var/lib/systemd/linger/guest")
      machine.fail("journalctl -b -u user@1666.service --grep='Started User Manager'")
      machine.fail("systemctl start user@1666.service", "systemctl is-active user@1666.service")
      machine.succeed(f"chown guest-seed:guest-seed {source}")
      machine.fail("systemctl is-active snowfall-guest.service", f"mountpoint -q {target}", table)
      assert machine.succeed("getfacl -cpn /mnt") == retained
      machine.succeed("chmod 0700 /home/zeno", start, stop)
      assert machine.succeed("getfacl -cpn /mnt") == plain

      # The disabled configuration's boot unit removed only the recorded images.
      machine.succeed(f"test ! -e {record}", f"test ! -e {base}/home.img", f"test ! -e {base}/games.img",
                      f"test -f {base}/unmanaged", f"grep -Fx visitor {source}/steamapps/{game}", purge)

      # A previous session may have left protections in place.
      machine.succeed(
          f"mount --bind {source} {target}",
          "nft add table inet snowfall_guest",
          "nft add chain inet snowfall_guest previous",
          f"mkdir -p {marker}",
      )
      previous = machine.succeed(table)
      before = machine.succeed(acl)
      machine.fail(start)
      machine.succeed(f"mountpoint -q {target}", f"test {source} -ef {target}", f"test ! -f {marker}")
      assert machine.succeed(table) == previous
      assert machine.succeed(acl) == before

      # With Guest still running, keep the new protections despite failure.
      machine.succeed(
          "systemctl reset-failed snowfall-guest.service",
          "systemd-run --uid=guest --service-type=exec ${pkgs.coreutils}/bin/sleep 120",
          f"mkdir -p {marker}",
      )
      machine.fail(start)
      machine.succeed(f"mountpoint -q {target}", f"test ! -f {marker}")
      assert machine.succeed(acl).count("user:${toString guest.uid}:---") == 2
      assert machine.succeed(table) == rules
    '';
  };
  hasRule =
    config: service: config.security.pam.services.${service}.rules.auth.snowfall-guest.enable or false;
  checkGreeter =
    config: name: other:
    let
      rules = config.security.pam.services.${name}.rules;
    in
    hasRule config name
    && hasRule config "kde"
    && !hasRule config other
    && rules.auth.snowfall-guest.order < rules.auth.login.order
    && rules.session.snowfall-guest.order < rules.session.login.order
    && rules.session.snowfall-guest.control == "requisite"
    && builtins.all (service: !hasRule config service) [
      "login"
      "su"
      "sudo"
      "systemd-user"
      "${name}-autologin"
      "${name}-greeter"
    ];
  assertValid =
    config:
    let
      failures = map (a: a.message) (builtins.filter (a: !a.assertion) config.assertions);
    in
    failures == [ ] || throw (builtins.concatStringsSep "\n" failures);
in
assert assertValid enabled && assertValid sddm && assertValid disabled;
assert enabled.services.displayManager.plasma-login-manager.enable;
assert checkGreeter enabled "plasmalogin" "sddm" && checkGreeter sddm "sddm" "plasmalogin";
assert guest.uid == 1666 && guest.group == "guest" && guest.extraGroups == [ ];
assert guest.homeMode == "0700" && guest.hashedPassword == "!" && !guest.autoSubUidGidRange;
assert guest.linger == false && enabled.security.polkit.enable;
assert !(builtins.elem "*" enabled.nix.settings.allowed-users);
assert !(builtins.elem "guest" enabled.nix.settings.allowed-users);
assert builtins.elem "zeno" enabled.nix.settings.allowed-users;
assert disabled.nix.settings.allowed-users == [ "*" ];
assert manager.overrideStrategy == "asDropin";
assert
  builtins.elem "snowfall-guest.service" manager.requires
  && builtins.elem "snowfall-guest.service" manager.after;
assert
  builtins.elem "multi-user.target" guard.wantedBy
  && builtins.elem "display-manager.service" guard.before;
assert builtins.all (name: builtins.elem name guard.after) [
  "local-fs.target"
  "firewall.service"
];
assert builtins.all (path: builtins.elem path guard.unitConfig.RequiresMountsFor) [
  "/run/media/zeno/personal"
  "/home/zeno"
];
assert builtins.elem "guest" enabled.services.openssh.settings.DenyUsers;
assert builtins.elem "sandfly" enabled.services.openssh.settings.DenyUsers;
assert seed.serviceConfig.User == "guest-seed";
assert enabled.users.users.guest-seed.isSystemUser && !enabled.users.users.guest-seed.isNormalUser;
assert !(builtins.elem "guest-seed" enabled.nix.settings.allowed-users);
assert
  sddm.sys.users.guest.homeMiB == 32768
  && sddm.sys.users.guest.tmpMiB == 8192
  && sddm.sys.users.guest.gamesMiB == 262144;
assert
  notice.unitConfig.ConditionUser == "guest"
  && builtins.elem "graphical-session.target" notice.wantedBy;
assert builtins.match ".*Shared Guest account.*" notice.serviceConfig.ExecStart != null;
assert !(disabled.systemd.user.services ? snowfall-guest-notice);
assert
  builtins.elem "multi-user.target" purge.wantedBy
  && !(enabled.systemd.services ? snowfall-guest-purge);
assert reset.wantedBy == [ ] && !(disabled.systemd.services ? snowfall-guest-reset);
assert !(disabled.users.users ? guest) && !(disabled.systemd.services ? snowfall-guest);
assert builtins.all
  (
    name:
    !hasRule disabled name && !(disabled.security.pam.services.${name}.rules.session ? snowfall-guest)
  )
  [
    "plasmalogin"
    "kde"
    "systemd-user"
  ];
assert
  !(disabled.systemd.services ? "user@1666") && !(disabled.systemd.services ? snowfall-guest-seed);
assert disabled.services.openssh.settings.DenyUsers == [ "sandfly" ];
{
  inherit (guard) script preStop;
  runtime = runtime.outPath;
  units = map (name: enabled.systemd.units.${name}.text) [
    "snowfall-guest.service"
    "snowfall-guest-seed.service"
    "snowfall-guest-visit.service"
    "snowfall-guest-reset.service"
    "user@1666.service"
  ];
  pam = [
    enabled.security.pam.services.kde.text
    enabled.security.pam.services.plasmalogin.text
    enabled.security.pam.services.systemd-user.text
    sddm.security.pam.services.sddm.text
  ];
}
