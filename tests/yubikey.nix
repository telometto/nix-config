{
  pkgs,
  snowfall,
  VARS,
}:
let
  inherit (pkgs) lib;
  fixture =
    {
      enable ? true,
      sudo ? false,
      kdeUnlock ? false,
      readers ? [ VARS.users.zeno.user ],
    }:
    (snowfall.extendModules {
      modules = [
        {
          sys.hardware.yubikey = {
            enable = lib.mkForce enable;
            sudo = lib.mkForce sudo;
            kdeUnlock = lib.mkForce kdeUnlock;
            readers = lib.mkForce readers;
          };
        }
      ];
    }).config;
  sudoWithoutReaders = fixture {
    sudo = true;
    readers = [ ];
  };
  missingReaders = fixture {
    kdeUnlock = true;
    readers = [ ];
  };
  usesKey = lib.hasInfix "pam_u2f.so";
  checkKey =
    control: pin: line:
    lib.hasPrefix "auth ${control} " line
    && usesKey line
    && lib.all (arg: lib.elem arg (lib.splitString " " line)) [
      "authfile=/var/lib/yubikey/u2f_keys"
      "origin=pam://snowfall"
      "userpresence=1"
      "userverification=0"
      "pinverification=${pin}"
    ]
    && !(lib.hasInfix "nouserok" line);
  checkPolicy =
    config: expected:
    let
      yubikey = config.sys.hardware.yubikey;
      pam = config.security.pam.services;
      authLines = service: lib.filter (lib.hasPrefix "auth ") (lib.splitString "\n" pam.${service}.text);
      keyServices = lib.filter (name: pam.${name}.enable && lib.any usesKey (authLines name)) (
        builtins.attrNames pam
      );
      locker = config.environment.etc."xdg/kscreenlockerrc".text or "";
      kde = authLines "kde-u2f";
      sudo = authLines "sudo";
    in
    assert lib.all (item: item.assertion || !(lib.hasPrefix "YubiKey " item.message)) config.assertions;
    assert keyServices == expected;
    assert lib.hasInfix "Universal2Factor=true" locker == lib.elem "kde-u2f" expected;
    assert
      lib.elem "kde-u2f" expected
      -> builtins.length kde == 1 && checkKey "required" "0" (builtins.head kde);
    assert lib.elem "sudo" expected -> checkKey "sufficient" "1" (builtins.head sudo);
    assert lib.any (lib.hasInfix "pam_unix.so") (
      if lib.elem "sudo" expected then builtins.tail sudo else sudo
    );
    assert lib.any (lib.hasInfix "pam_unix.so") (authLines "kde");
    assert lib.any (lib.hasInfix "pam_kwallet5.so") (authLines "login");
    assert expected != [ ] -> config.users.groups.yubikey-pam.members == yubikey.readers;
    assert yubikey.enable -> config.programs.yubikey-manager.enable && config.services.pcscd.enable;
    true;
  checkHost =
    config:
    let
      yubikey = config.sys.hardware.yubikey;
      home = config.home-manager.users.${VARS.users.zeno.user};
      expected = lib.optionals yubikey.enable (
        lib.optional yubikey.kdeUnlock "kde-u2f" ++ lib.optional yubikey.sudo "sudo"
      );
    in
    assert checkPolicy config expected;
    assert yubikey.enable -> lib.any (p: lib.getName p == "yubioath-flutter") home.home.packages;
    assert
      yubikey.enable
      -> home.services.gpg-agent.enableScDaemon && home.programs.gpg.scdaemonSettings.disable-ccid;
    assert home.services.ssh-agent.enable && !home.services.gpg-agent.enableSshSupport;
    assert home.programs.git.settings.gpg.format == "ssh";
    true;
in
assert checkHost (fixture {
  enable = false;
  sudo = true;
  kdeUnlock = true;
});
assert checkPolicy (fixture { }) [ ];
assert checkPolicy (fixture { sudo = true; }) [ "sudo" ];
assert checkPolicy sudoWithoutReaders [ "sudo" ];
assert checkPolicy (fixture { kdeUnlock = true; }) [ "kde-u2f" ];
assert checkPolicy
  (fixture {
    sudo = true;
    kdeUnlock = true;
  })
  [
    "kde-u2f"
    "sudo"
  ];
assert lib.any (
  item:
  !item.assertion
  && item.message == "YubiKey KDE unlock requires at least one sys.hardware.yubikey.readers entry."
) missingReaders.assertions;
assert checkHost snowfall.config;
pkgs.runCommand "snowfall-yubikey" { } "touch $out"
