# R-07 host ingress preparation and access decisions

`sys.security.hostIngress` is implemented and **disabled on all hosts**. No
listener, firewall opening, NFS export, route or Tailnet policy is changed.
The guard can be reviewed independently while the access matrix below awaits
operator choices. R-07 remains In progress; production source restrictions and
denied-path acceptance remain unfinished.

## Source inventory and decisions

This table records declarations at main `6e802366a`, not observed listeners or
reachability. Empty host firewall lists do not cancel openings added by service
modules. DHCP/RA and IPv6 forwarding are enabled on Blizzard; IPv6 needs an
explicit authorization decision for every surface.

| Surface | Current public source | Decision before a host patch |
| --- | --- | --- |
| Human SSH | Server role enables OpenSSH and its firewall opening; key-only defaults. Tailscale SSH is a separate authorization plane | Preserve accepted LAN SSH and console recovery. Name management LAN prefixes, exact Tailnet identities/peers, IPv6 prefixes and socket/service ownership |
| NFS/RPC | Blizzard opens TCP **and UDP** 111, 2049, 4000–4002; exports default empty | Name actual storage clients and addresses, whether NFSv4/TCP-only is acceptable, and whether the disabled Paperless guest is a future client |
| Samba | Upstream firewall opening, authenticated share; nmbd/winbindd disabled | Name storage clients/interfaces and IPv6 policy; decide required SMB transports |
| Scrutiny | TCP 11001 opens the firewall without an explicit listener bind | Choose proxy-only loopback or direct management access and approved sources |
| RustDesk server | Host enables upstream-managed service ports | Confirm required direct-IP/server consumers and transports; preserve recovery access |
| Traefik | Host ports 80/443; loopback-only trusted forwarded headers | Preserve intended public HTTP paths. Header attribution is separate from ingress authorization |
| Subtitle helpers | Enabled Lingarr/LibreTranslate publish unqualified 11025/11026; other helper ports depend on enabled components | Confirm container-to-container, host and remote consumers before binding loopback or removing publication; a firewall INPUT guard alone does not cover container DNAT |
| Metrics / scan exceptions | Grafana/Prometheus bind loopback; VictoriaMetrics binds Tailnet IPv4 with Basic Auth; Sandfly has its own early exact-peer guard and IPv6 denial | Preserve those dedicated contracts. Inventory exporter binds and admitted management sources separately |
| Immich ML | TCP 3003 binds bridge gateway; bridge permission covers the bridge | Identify allowed guest clients; coordinate with host-owned VM policy |
| VM forwards | qBittorrent 11030, SABnzbd 11031, Firefox 11052/11053, Immich 11070 and WireGuard UDP 51820 are separate publication paths | Decide which forwards remain, exact remote sources/interfaces, IPv6 support and recovery path; test DNAT/FORWARD separately |

Relevant owning declarations are [host networking](../hosts/blizzard/networking.nix),
[storage](../hosts/blizzard/storage/), [VM forwards](../hosts/blizzard/virtualisation/microvms.nix),
[Traefik](../hosts/blizzard/security/traefik.nix),
[subtitle publication](../containers/subtitle-stack.nix),
[OpenSSH](../modules/services/openssh.nix) and the linked dedicated service guards.
The host advertises the MicroVM subnet through Tailscale; advertised intent
does not establish current route approval or live reachability.

## Disabled host listener guard

Each rule declares one TCP/UDP port, its owning systemd services, and separate
IPv4/IPv6 peer lists. A peer is an exact interface plus source and destination
CIDR. An empty family list denies that family. There is no implicit whole-LAN,
whole-Tailnet or bridge permission and no automatic firewall opening.

Illustrative **synthetic** declaration, not a proposed real client:

```nix
sys.security.hostIngress = {
  enable = true;
  rules.management-example = {
    protocol = "tcp";
    port = 18080;
    services = [ "example-service" ];
    ipv4 = [{
      interface = "tailscale0";
      source = "192.0.2.2/32";
      destination = "192.0.2.1/32";
    }];
    ipv6 = []; # Deliberate denial, not an inferred IPv6 requirement.
  };
};
```

The module requires the enabled NixOS `networking.firewall.backend = "iptables"`
implementation with nftables disabled. Evaluation rejects the nftables and
Firewalld implementations, even if Firewalld itself uses iptables.

It guards incoming packets to local unicast, broadcast and multicast destinations
in raw PREROUTING, before an unconditional Tailscale
INPUT acceptance can bypass ordinary NixOS rules. IPv6 uses separate LOCAL and MULTICAST selectors because a combined mask does not provide OR semantics in the pinned kernel. Both families first receive
temporary denies. Dedicated hashed chains are replaced using the native
`iptables-restore --noflush` transactions; transition denies are removed only
after every family succeeds. Stop/reload failures retain denial. Owning services
require and start after the firewall and participate in firewall restarts.
The declaration must list every owning service, including a service behind any
socket activation; socket-activated use needs separate acceptance before adoption.

Address tokens reject shell/rule injection characters. The kernel parser checks
full CIDR semantics when installing the transaction; invalid CIDRs fail with
transition denies retained. This does not claim evaluation-time semantic IP
validation. Duplicate protocol/port policies are rejected rather than silently
intersecting allowlists.

The reusable pattern reconciles the existing [Sandfly guard](../lib/sandfly-firewall.nix)
and [draft #7228 NFS guard](https://github.com/telometto/nix-config/blob/3eda5bc6a5e9d9faf06892522bf0fe15cdecd4e1/lib/nfs-firewall.nix).
It does not copy the draft's selected clients, IPv4-only NFS policy or Paperless
enablement. NFS protocol/version restrictions, exports and helper port decisions
remain a separate reviewed host change after the access contract is approved.

## Boundaries and change lifecycle

- This is a host listener guard, not a service bind, authentication policy or
  complete network policy. Local OUTPUT/self-access is outside its contract.
  Interface/source matches are not cryptographic identity; Tailnet ACLs and
  anti-spoofing remain separate controls.
- Directly routed unicast guest destinations do not match LOCAL; protected-port broadcast/multicast traffic is guarded even if a multicast route would also forward it. A packet initially
  addressed to the host before DNAT **can** match it. Do not use a guarded port
  for a guest/container forward without an explicit combined policy and test.
  Existing R-01 host-owned guest isolation is unchanged.
- Dedicated raw chains survive firewall stop on purpose. Renaming/removing a
  rule, changing its port or disabling the module requires a reviewed cleanup
  of the old owned hooks/chains after a replacement policy is verified. Do not
  flush raw PREROUTING or remove unrelated Sandfly/Jellyfin/NFS rules. Retained
  guards may deny retired ports until that cleanup; this preparation does not
  implement automatic decommissioning.
- Initial startup requires functioning kernel firewall tools and complete
  ownership declarations. Socket activation, late interface/address arrival,
  live tailscaled ordering and concurrent firewall writers need acceptance.
  R-12's tested management/console rollback must precede a restrictive SSH patch.

## Validation and acceptance

Public tests run the rendered shell scripts against an external iptables
transaction model. They check both address families, source/destination/interface
restriction, denied broadcast/multicast delivery, idempotent reload/stop, client rotation, IPv4/IPv6 transaction
failures, transition denial, other ports and routed destinations. Native NixOS
evaluation checks disabled defaults, no port openings, listener ordering, empty
policy/duplicate tuple rejection, acceptance of the iptables implementation and
rejection of nftables and valid Firewalld configurations.

The disposable kernel VM fixture tests TCP/UDP and allowed/denied IPv4/IPv6
paths plus broadcast/multicast denial (with a working unguarded control listener) against a synthetic `tailscale0` link and an unconditional earlier INPUT
accept, including reload/restart/stop. Its system and driver build and Python
type/lint checks pass locally. The complete fixture passed KVM CI at source
revision `a3fee16d014ad37ca967a5762a7515fa8d0a2a6b` on 2026-12-05
([passing Flake Check](https://github.com/telometto/nix-config/actions/runs/47465685461)).
This includes the working non-unicast controls and denied protected paths.
Synthetic links do not prove live Tailscale policy, route approval or host
acceptance, and no production allowlist was selected by that success.

Operator questions for `codex/r07-host-ingress-preparation`: complete each row's
allowed identities/CIDRs/interfaces/IPv6 decision; approve NFS protocol/client
changes and helper publication; name direct VM/container consumers; identify
the management/console recovery path and acceptance window. Then implement
selected host/forward policies, verify effective listeners and both denied and
allowed paths, and roll out through R-12. No live probes or changes occurred.
