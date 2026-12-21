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
          ../hosts/snowfall/guest
          extra
        ];
        users.mutableUsers = false;
        users.users.fixture = {
          isNormalUser = true;
          extraGroups = [ "wheel" ];
          openssh.authorizedKeys.keys = [ "fixture" ];
        };
        services = {
          displayManager.sddm = {
            enable = true;
            wayland.enable = true;
          };
          desktopManager.plasma6.enable = true;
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
  enabled = evaluate { sys.users.guest.enable = true; };
  disabled = evaluate { sys.users.guest.enable = false; };
  guest = enabled.users.users.guest;
  guard = enabled.systemd.services.snowfall-guest;
  seed = enabled.systemd.services.snowfall-guest-seed;
  pkgs = import nixpkgs { system = "x86_64-linux"; };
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
      virtualisation.emptyDiskImages = [ 256 ];
      virtualisation.fileSystems."/run/media/zeno/personal" = {
        fsType = "btrfs";
        device = "/dev/vdb";
        autoFormat = true;
        options = [ "X-mount.mkdir" ];
      };
      users.users.zeno.isNormalUser = true;
      users.groups.guest.gid = enabled.users.groups.guest.gid;
      users.users.guest = {
        inherit (guest) uid group isNormalUser;
      };
      environment.systemPackages = with pkgs; [
        acl
        diffutils
        nftables
        util-linux
      ];
      # Exercise the evaluated guard without starting the graphical desktop.
      systemd.services.snowfall-guest = {
        inherit (guard) script preStop;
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
      systemd.services.snowfall-guest-seed = {
        inherit (seed) requires after serviceConfig;
        path = [ probe ] ++ seed.path;
      };
    };
    testScript = ''
      machine.wait_for_unit("multi-user.target")
      base = "/run/media/zeno/personal/.snowfall-guest"
      source = f"{base}/SteamLibrary"
      target = "/srv/guest-steam"
      marker = "/run/snowfall-guest/allowed"
      start = "systemctl start snowfall-guest.service"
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
      machine.succeed(f"test ! -f {marker}")
      machine.fail(f"mountpoint -q {target}", table)
      assert machine.succeed(acl) == original
      machine.succeed(f"chown guest:guest {source}")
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
      assert machine.succeed(acl).count("user:${toString guest.uid}:---") == 2
      rules = machine.succeed(table)
      assert "meta skuid ${toString guest.uid} jump guest" in rules
      # Both ports have real listeners. Only Guest's ordinary connection should fail.
      for port in (27060, 28080):
          machine.succeed(f"systemd-run --unit=listen-{port} ${pkgs.netcat}/bin/nc -dlk 127.0.0.1 {port}")
          machine.wait_for_open_port(port, addr="127.0.0.1")

      def check_connections() -> None:
          connect = "nc -z -w 2 127.0.0.1"
          machine.succeed(f"runuser -u zeno -- {connect} 28080", f"runuser -u guest -- {connect} 27060")
          machine.fail(f"runuser -u guest -- {connect} 28080")

      check_connections()
      # The UID jump alone must not satisfy the denial check.
      machine.succeed("nft flush chain inet snowfall_guest guest", "runuser -u guest -- nc -z -w 2 127.0.0.1 28080")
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
          f"runuser -u guest -- sh -c 'echo visitor > {apps}/{game}'",
          f"grep -Fx original {owner}/{game}", f"echo updated > {owner}/{game}",
          seed, f"grep -Fx visitor {apps}/{game}",
      )
      check_resume()
      machine.succeed(stop)
      assert machine.succeed(acl) == original

      # With no automatic guard startup, reboot clears kernel state but the
      # root disk retains /mnt's ACL after an indeterminate process check.
      machine.succeed(start, f"echo 2 > {guard_probe}", stop)
      retained = machine.succeed("getfacl -cpn /mnt")
      assert "user:${toString guest.uid}:---" in retained
      machine.shutdown()
      machine.start()
      machine.wait_for_unit("multi-user.target")
      machine.fail("systemctl is-active snowfall-guest.service", f"mountpoint -q {target}", table)
      assert machine.succeed("getfacl -cpn /mnt") == retained
      machine.succeed("chmod 0700 /home/zeno", start, stop)
      assert machine.succeed("getfacl -cpn /mnt") == plain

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
  hasRule = service: enabled.security.pam.services.${service}.rules.auth ? snowfall-guest;
  assertValid =
    config:
    let
      failures = map (a: a.message) (builtins.filter (a: !a.assertion) config.assertions);
    in
    failures == [ ] || throw (builtins.concatStringsSep "\n" failures);
in
assert assertValid enabled && assertValid disabled;
assert guest.uid == 1666 && guest.group == "guest" && guest.extraGroups == [ ];
assert guest.homeMode == "0700" && guest.hashedPassword == "!" && !guest.autoSubUidGidRange;
assert hasRule "sddm" && hasRule "kde" && !hasRule "login" && !hasRule "sudo" && !hasRule "su";
assert
  enabled.security.pam.services.sddm.rules.auth.snowfall-guest.order
  < enabled.security.pam.services.sddm.rules.auth.login.order;
assert builtins.elem "guest" enabled.services.openssh.settings.DenyUsers;
assert builtins.elem "sandfly" enabled.services.openssh.settings.DenyUsers;
assert seed.serviceConfig.User == "guest";
assert !(disabled.users.users ? guest) && !(disabled.systemd.services ? snowfall-guest);
assert !(disabled.security.pam.services.sddm.rules.auth ? snowfall-guest);
assert disabled.services.openssh.settings.DenyUsers == [ "sandfly" ];
{
  inherit (guard) script preStop;
  runtime = runtime.outPath;
  units = map (name: enabled.systemd.units.${name}.text) [
    "snowfall-guest.service"
    "snowfall-guest-seed.service"
  ];
  pam = map (name: enabled.security.pam.services.${name}.text) [
    "kde"
    "sddm"
  ];
}
