# Real downloader processes, synthetic writable data and no external network.
{ pkgs }:
let
  fixturePkgs = import pkgs.path {
    system = pkgs.stdenv.hostPlatform.system;
    config.allowUnfreePredicate = pkg: pkgs.lib.getName pkg == "unrar";
  };
  rootProbe = pkgs.runCommand "downloader-suid-probe" { nativeBuildInputs = [ pkgs.stdenv.cc ]; } ''
    $CC ${pkgs.writeText "probe.c" ''
      #include <stdio.h>
      #include <unistd.h>
      int main(void) { printf("%u\n", (unsigned)geteuid()); return 0; }
    ''} -o "$out"
  '';
  child = pkgs.writeShellScript "downloader-postprocess-fixture" ''
    set -eu
    printf 'shared fixture\n' > "/data/$1.incomplete"
    ${pkgs.coreutils}/bin/mv "/data/$1.incomplete" "/data/$1.complete"
  '';
  probe = pkgs.writeText "downloader-sandbox-probe.py" ''
    import errno
    import os
    from pathlib import Path
    import subprocess
    import sys
    name, state = sys.argv[1:]
    status = Path("/proc/self/status").read_text()
    assert "NoNewPrivs:\t1" in status
    assert "CapBnd:\t0000000000000000" in status
    assert subprocess.check_output(["/var/lib/r13-fixture/root-probe"], text=True).strip() == str(os.getuid())
    assert not Path("/dev/r13-host-marker").exists()
    assert not Path("/tmp/r13-host-marker").exists()
    for path in (Path("/var/lib/r13-world-writable") / name, Path("/etc/r13-world-writable")):
        try:
            path.write_text("must fail")
        except OSError as error:
            assert error.errno in (errno.EROFS, errno.EACCES)
        else:
            raise AssertionError("protected filesystem became writable")
    subprocess.check_call(["${child}", name])
    assert Path("/data/" + name + ".complete").read_text() == "shared fixture\n"
    Path(state, "sandbox-fixture-passed").write_text("passed")
  '';
  qbtConfig = pkgs.writeText "synthetic-qbittorrent.conf" ''
    [LegalNotice]
    Accepted=true
    [Preferences]
    WebUI\LocalHostAuth=false
    [BitTorrent]
    Session\DHTEnabled=false
    Session\LSDEnabled=false
    Session\PeXEnabled=false
  '';
  sabConfig = pkgs.writeText "synthetic-sabnzbd.ini" ''
    __version__ = 19
    [misc]
    api_key = 00000000000000000000000000000000
    nzb_key = 00000000000000000000000000000000
    download_dir = /data/incomplete
    complete_dir = /data/complete
    auto_browser = 0
    check_new_rel = 0
  '';
in
fixturePkgs.testers.runNixOSTest {
  name = "downloader-sandbox-runtime";
  nodes.machine = { config, lib, ... }: {
    imports = [
      ../modules/services/qbittorrent.nix
      ../modules/services/sabnzbd.nix
    ];
    _module.args.consts = import ../lib/constants.nix;
    system.stateVersion = "26.11";
    virtualisation = {
      memorySize = 2048;
      vlans = [ ];
      qemu.networkingOptions = lib.mkForce [ "-nic none" ];
    };
    sys.services = {
      qbittorrent = {
        enable = true;
        webPort = 18080;
        torrentPort = null;
        sandbox.extraReadWritePaths = [ "/data" ];
      };
      sabnzbd = {
        enable = true;
        port = 18081;
        sandbox.extraReadWritePaths = [ "/data" ];
      };
    };
    systemd.services = {
      downloader-fixture-prepare = {
        wantedBy = [ "multi-user.target" ];
        before = [
          "qbittorrent.service"
          "sabnzbd.service"
        ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        script = ''
          install -d -m 2775 -o root -g users /data
          install -d -m 0777 /var/lib/r13-world-writable
          install -d -m 0755 /var/lib/r13-fixture
          install -o root -g root -m 4755 ${rootProbe} /var/lib/r13-fixture/root-probe
          touch /etc/r13-world-writable /dev/r13-host-marker /tmp/r13-host-marker
          chmod 0666 /etc/r13-world-writable
          # install -d applies ownership to explicit targets, not new parents.
          install -d -m 0750 -o qbittorrent -g qbittorrent /var/lib/qbittorrent/qBittorrent /var/lib/qbittorrent/qBittorrent/config
          install -m 0600 -o qbittorrent -g qbittorrent ${qbtConfig} /var/lib/qbittorrent/qBittorrent/config/qBittorrent.conf
          install -m 0600 -o sabnzbd -g sabnzbd ${sabConfig} /var/lib/sabnzbd/sabnzbd.ini
        '';
      };
      qbittorrent = {
        requires = [ "downloader-fixture-prepare.service" ];
        after = [ "downloader-fixture-prepare.service" ];
        # Match the real guest's shared-media group override.
        serviceConfig = {
          Group = lib.mkForce "users";
          SupplementaryGroups = lib.mkForce [ config.sys.services.qbittorrent.group ];
        };
        preStart = "${pkgs.python3}/bin/python3 -B ${probe} qbittorrent /var/lib/qbittorrent";
      };
      sabnzbd = {
        requires = [ "downloader-fixture-prepare.service" ];
        after = [ "downloader-fixture-prepare.service" ];
        preStart = "${pkgs.python3}/bin/python3 -B ${probe} sabnzbd /var/lib/sabnzbd";
      };
    };
    environment.systemPackages = with pkgs; [ curl ];
  };
  testScript = ''
    def wait_for_apis() -> None:
        try:
            machine.wait_until_succeeds("curl -fsS http://127.0.0.1:18080/api/v2/app/version | grep -E '^v[0-9]'", timeout=120)
            machine.wait_until_succeeds("curl -fsS 'http://127.0.0.1:18081/api?mode=version&apikey=00000000000000000000000000000000' | grep -q version", timeout=120)
        except Exception:
            print(machine.succeed("journalctl -b -u qbittorrent.service -u sabnzbd.service -n 60 --no-pager"))
            raise

    start_all()
    for name in ("qbittorrent", "sabnzbd"):
        machine.wait_for_unit(name + ".service")
        machine.succeed("test -f /var/lib/" + name + "/sandbox-fixture-passed")
        # The baseline succeeds outside the unit, proving DAC alone did not
        # cause the protected-path and setuid denials inside the sandbox.
        assert machine.succeed("runuser -u " + name + " -- /var/lib/r13-fixture/root-probe").strip() == "0"
        machine.succeed("runuser -u " + name + " -- touch /var/lib/r13-world-writable/unsandboxed-" + name)
        machine.succeed("test $(stat -c %G /data/" + name + ".complete) = users")
    machine.succeed("test $(stat -c %U /var/lib/qbittorrent/qBittorrent) = qbittorrent")
    wait_for_apis()
    for name in ("qbittorrent", "sabnzbd"):
        machine.succeed("systemctl restart " + name + ".service")
        machine.wait_for_unit(name + ".service")
        machine.succeed("test -f /var/lib/" + name + "/sandbox-fixture-passed")
    wait_for_apis()
  '';
}
