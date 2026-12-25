{ nixpkgs, system }:
let
  inherit (nixpkgs) lib;
  fixture = lib.nixosSystem {
    inherit system;
    modules = [
      ../scripts/steam-sdr.nix
      {
        services.steam-sdr.player = "test-player";
        users.users.test-player.isNormalUser = true;
        programs.steam.enable = true;
        system.stateVersion = "26.11";
      }
    ];
  };
  inherit (fixture) config pkgs;
  socket = config.systemd.sockets.steam-sdr.socketConfig;
  service = config.systemd.services.steam-sdr.serviceConfig;
  isClient = pkg: lib.getName pkg == "steam-sdr";
  clientFor = host: lib.findFirst isClient null host.config.environment.systemPackages;
  sameSteamClient =
    host:
    let
      steamClient = lib.findFirst isClient null host.config.programs.steam.extraPackages;
    in
    steamClient != null && steamClient.outPath == (clientFor host).outPath;
  madrid = fixture.extendModules {
    modules = [ { services.steam-sdr.allowedPops = [ "mad" ]; } ];
  };
  external = fixture.extendModules {
    modules = [ { services.steam-sdr.player = lib.mkForce "external-player"; } ];
  };
  warnsAboutPlayer = host: lib.any (lib.hasInfix "services.steam-sdr.player") host.config.warnings;
in
assert !(warnsAboutPlayer fixture);
assert warnsAboutPlayer external;
assert external.config.systemd.sockets.steam-sdr.socketConfig.SocketUser == "external-player";
assert socket.ListenStream == "/run/steam-sdr.sock";
assert socket.SocketUser == "test-player" && socket.SocketMode == "0600";
assert lib.hasInfix " _serve " service.ExecStart;
assert service.DynamicUser && service.CapabilityBoundingSet == [ "CAP_NET_ADMIN" ];
assert sameSteamClient fixture;
assert sameSteamClient madrid;
assert madrid.config.systemd.services.steam-sdr.serviceConfig.ExecStart == service.ExecStart;
pkgs.runCommand "steam-sdr-tests" { nativeBuildInputs = [ pkgs.python3 ]; } ''
  mkdir scripts tests
  cp ${../scripts/steam-sdr.py} scripts/steam-sdr.py
  cp ${./steam_sdr_test.py} tests/steam_sdr_test.py
  python3 -IB tests/steam_sdr_test.py

  cat > feed.json <<'JSON'
  {"pops": {
    "mad": {"relays": [{"ipv4": "192.0.2.1"}]},
    "lhr": {"relays": [{"ipv4": "192.0.2.3"}]},
    "other": {"relays": [{"ipv4": "192.0.2.1"}, {"ipv4": "192.0.2.2", "ipv6": "2001:db8::1"}]}
  }}
  JSON
  export SDR_URL="file://$PWD/feed.json"
  ${clientFor fixture}/bin/steam-sdr ips > actual
  printf '%s\n' 192.0.2.2 2001:db8::1 > expected
  diff -u expected actual
  unset STEAM_SDR_ALLOWED_POPS
  python3 -I scripts/steam-sdr.py ips > standalone
  diff -u actual standalone
  ${clientFor madrid}/bin/steam-sdr ips > actual
  printf '%s\n' 192.0.2.2 192.0.2.3 2001:db8::1 > expected
  diff -u expected actual
  touch "$out"
''
