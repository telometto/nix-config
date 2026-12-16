# Synthetic links exercise kernel hook order, not real tailscaled or ACLs.
{ pkgs }:
let
  server = pkgs.writeText "r07-listener.py" ''
    import socket
    import struct
    import threading
    import time
    def serve(family, kind, port):
        sock = socket.socket(family, kind)
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        if family == socket.AF_INET6:
            sock.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1)
        sock.bind(("::" if family == socket.AF_INET6 else "0.0.0.0", port))
        if kind == socket.SOCK_DGRAM:
            # Links are created after boot. The test restarts us afterward and
            # proves group delivery on the unguarded control port.
            try:
                if family == socket.AF_INET:
                    sock.setsockopt(socket.IPPROTO_IP, socket.IP_ADD_MEMBERSHIP,
                                    socket.inet_aton("239.7.0.1") + socket.inet_aton("192.0.2.1"))
                else:
                    group = socket.inet_pton(socket.AF_INET6, "ff02::114")
                    index = struct.pack("@I", socket.if_nametoindex("tailscale0"))
                    sock.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_JOIN_GROUP, group + index)
            except OSError:
                pass
        if kind == socket.SOCK_STREAM:
            sock.listen()
        while True:
            if kind == socket.SOCK_STREAM:
                conn, _ = sock.accept()
                conn.sendall(b"ok")
                conn.close()
            else:
                _, peer = sock.recvfrom(1024)
                sock.sendto(b"ok", peer)
    for family in (socket.AF_INET, socket.AF_INET6):
        for kind, port in ((socket.SOCK_STREAM, 18080), (socket.SOCK_DGRAM, 18081), (socket.SOCK_DGRAM, 18082)):
            threading.Thread(target=serve, args=(family, kind, port), daemon=True).start()
    while True:
        time.sleep(60)
  '';
  client = pkgs.writeText "r07-client.py" ''
    import socket
    import sys
    family, source, destination, port, protocol = sys.argv[1:]
    sock = socket.socket(socket.AF_INET6 if family == "6" else socket.AF_INET,
                         socket.SOCK_DGRAM if protocol == "udp" else socket.SOCK_STREAM)
    sock.settimeout(1)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
    sock.bind((source, 0))
    if family == "6" and destination.startswith("ff"):
        index = socket.if_nametoindex("peer0")
        sock.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_MULTICAST_IF, index)
        target = (destination, int(port), 0, index)
    else:
        if family == "4" and destination.startswith("239."):
            sock.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_IF, socket.inet_aton(source))
        target = (destination, int(port))
    if protocol == "udp":
        sock.sendto(b"probe", target)
        payload, peer = sock.recvfrom(16)
        assert payload == b"ok"
        assert peer[0] == ("192.0.2.1" if family == "4" else "fd00:7::1")
    else:
        sock.connect(target)
        assert sock.recv(16) == b"ok"
  '';
  peer4 = {
    interface = "tailscale0";
    source = "192.0.2.2/32";
    destination = "192.0.2.1/32";
  };
  peer6 = {
    interface = "tailscale0";
    source = "fd00:7::2/128";
    destination = "fd00:7::1/128";
  };
in
pkgs.testers.runNixOSTest {
  name = "host-ingress-runtime";
  nodes.machine = {
    imports = [ ../modules/security/host-ingress.nix ];
    system.stateVersion = "26.11";
    sys.security.hostIngress = {
      enable = true;
      rules = {
        tcp = {
          protocol = "tcp";
          port = 18080;
          ipv4 = [ peer4 ];
          ipv6 = [ peer6 ];
          services = [ "guard-fixture" ];
        };
        udp = {
          protocol = "udp";
          port = 18081;
          ipv4 = [ peer4 ];
          services = [ "guard-fixture" ];
        };
      };
    };
    # The test owns these links and assigns their addresses explicitly.
    networking.dhcpcd.denyInterfaces = [
      "tailscale0"
      "peer0"
    ];
    networking.firewall = {
      allowedTCPPorts = [ 18080 ];
      allowedUDPPorts = [
        18081
        18082
      ];
      checkReversePath = false;
    };
    systemd.services.guard-fixture = {
      wantedBy = [ "multi-user.target" ];
      serviceConfig.ExecStart = "${pkgs.python3}/bin/python3 -B ${server}";
    };
  };
  testScript = ''
    start_all()
    machine.wait_for_unit("guard-fixture.service")
    machine.succeed("ip netns add client; ip link add tailscale0 type veth peer name peer0; ip link set peer0 netns client; ip link set tailscale0 up; ip -n client link set lo up; ip -n client link set peer0 up")
    machine.succeed("ip addr add 192.0.2.1/24 dev tailscale0; ip -n client addr add 192.0.2.2/24 dev peer0; ip -n client addr add 192.0.2.3/24 dev peer0")
    machine.succeed("ip -6 addr add fd00:7::1/64 dev tailscale0 nodad; ip -n client -6 addr add fd00:7::2/64 dev peer0 nodad; ip -n client -6 addr add fd00:7::3/64 dev peer0 nodad")
    machine.succeed("ip -n client route add 224.0.0.0/4 dev peer0; ip -n client -6 route add ff00::/8 dev peer0; systemctl restart guard-fixture.service")

    def verify():
        # Type=simple readiness does not wait for all six listener threads.
        machine.wait_until_succeeds(
            "test $(ss -H -lntu '( sport = :18080 or sport = :18081 or sport = :18082 )' | wc -l) = 6",
            timeout=30,
        )
        # Simulate an earlier unconditional INPUT accept on the overlay link.
        for tool in ("iptables", "ip6tables"):
            machine.succeed(tool + " -I INPUT 1 -i tailscale0 -j ACCEPT")
        for family, prefix, destination in (("4", "192.0.2.", "192.0.2.1"), ("6", "fd00:7::", "fd00:7::1")):
            for protocol, port in (("tcp", 18080), ("udp", 18081)):
                for suffix in ("2", "3"):
                    command = "ip netns exec client ${pkgs.python3}/bin/python3 -B ${client} " + f"{family} {prefix}{suffix} {destination} {port} {protocol}"
                    allowed = suffix == "2" and (family == "4" or protocol == "tcp")
                    if allowed:
                        # Retry allowed traffic within a bound for transient UDP loss.
                        machine.wait_until_succeeds(command, timeout=30)
                    else:
                        machine.fail(command)
        for family, source, destination in (("4", "192.0.2.2", "192.0.2.255"), ("4", "192.0.2.2", "239.7.0.1"), ("6", "fd00:7::2", "ff02::114")):
            command = "ip netns exec client ${pkgs.python3}/bin/python3 -B ${client} " + f"{family} {source} {destination} "
            machine.wait_until_succeeds(command + "18082 udp")
            machine.fail(command + "18081 udp")

    with subtest("TCP UDP IPv4 IPv6 and pre-INPUT denied paths"):
        verify()
    with subtest("firewall reload and restart retain policy and listener startup"):
        for action in ("reload", "restart"):
            machine.succeed("systemctl " + action + " firewall.service")
            machine.wait_for_unit("guard-fixture.service")
            verify()
    with subtest("firewall stop closes owning service and leaves transition denies"):
        machine.succeed("systemctl stop firewall.service")
        machine.fail("systemctl is-active --quiet guard-fixture.service")
        machine.succeed("iptables -t raw -S PREROUTING | grep -q r07-transition; ip6tables -t raw -S PREROUTING | grep -q r07-transition")
        machine.succeed("systemctl start firewall.service guard-fixture.service")
        machine.wait_for_unit("guard-fixture.service")
        verify()
  '';
}
