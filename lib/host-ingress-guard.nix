# Raw PREROUTING precedes Tailscale's host INPUT acceptance. This helper does
# not open ports, choose clients, or authorize routed/DNAT guest publication.
{ lib, rules }:
let
  families = [
    {
      tool = "iptables";
      field = "ipv4";
      addressTypes = [
        "LOCAL"
        "BROADCAST"
        "MULTICAST"
      ];
    }
    {
      tool = "ip6tables";
      field = "ipv6";
      addressTypes = [
        "LOCAL"
        "MULTICAST"
      ];
    }
  ];
  chainFor =
    rule:
    "R07_"
    + builtins.substring 0 16 (
      builtins.hashString "sha256" (
        builtins.toJSON [
          rule.name
          rule.protocol
          rule.port
        ]
      )
    );
  ingress =
    rule: addressType:
    "-m addrtype --dst-type ${addressType} -p ${rule.protocol} --dport ${toString rule.port}";
  transition =
    rule: addressType: "${ingress rule addressType} -m comment --comment r07-transition -j DROP";
  each =
    render:
    lib.concatMapStringsSep "\n" (
      rule: lib.concatMapStringsSep "\n" (family: render rule family) families
    ) rules;
  deny =
    rule: family:
    lib.concatMapStringsSep "\n" (addressType: ''
      if ! ${family.tool} -w -t raw -C PREROUTING ${transition rule addressType} 2>/dev/null; then
        ${family.tool} -w -t raw -I PREROUTING 1 ${transition rule addressType}
      fi
    '') family.addressTypes;
in
{
  extraCommands = ''
    set -e
    ${each deny}
    ${each (
      rule: family:
      let
        chain = chainFor rule;
      in
      ''
        ${family.tool}-restore -w --noflush <<'R07_RULES'
        *raw
        :${chain} - [0:0]
        -F ${chain}
        ${lib.concatMapStringsSep "\n" (
          peer: "-A ${chain} -i ${peer.interface} -s ${peer.source} -d ${peer.destination} -j RETURN"
        ) rule.${family.field}}
        -A ${chain} -j DROP
        COMMIT
        R07_RULES
        ${lib.concatMapStringsSep "\n" (addressType: ''
          if ! ${family.tool} -w -t raw -C PREROUTING ${ingress rule addressType} -j ${chain} 2>/dev/null; then
            ${family.tool} -w -t raw -I PREROUTING 1 ${ingress rule addressType} -j ${chain}
          fi
        '') family.addressTypes}
      ''
    )}
    # Remove transition denies only after every family's policy is complete.
    ${each (
      rule: family:
      lib.concatMapStringsSep "\n" (addressType: ''
        while ${family.tool} -w -t raw -D PREROUTING ${transition rule addressType} 2>/dev/null; do :; done
      '') family.addressTypes
    )}
  '';
  extraStopCommands = ''
    set -e
    ${each deny}
  '';
}
