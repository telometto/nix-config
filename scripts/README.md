# Steam Datagram Relay filtering on NixOS

The optional [Steam SDR module](steam-sdr.nix) targets native Steam on Snowfall.
It installs `steam-sdr` and `nft` and keeps the existing NixOS firewall backend.
The host loader does not scan `scripts/`.
For another host, keep the Nix and Python files together.

To run the offline tests from the repository root, use
`python3 -IB tests/steam_sdr_test.py`. They use a temporary cgroup tree and
mock nftables. To also evaluate the NixOS module and compare the standalone
and packaged `ips` commands against a local feed, run
`nix build --no-link .#checks.x86_64-linux.steam-sdr`.
To check socket activation, cleanup and IPv4 and IPv6 UDP delivery inside and
outside the game scope before and after refresh in a disposable NixOS VM, run
`nix build --no-link .#checks.x86_64-linux.steam-sdr-runtime`.
To preview the live blocklist without installing the module, run
`python3 -I scripts/steam-sdr.py ips`.

## Install

Exit CS2. If the old script installed global rules, run the previous steam-sdr.sh with
the unblock argument first. Repeat for any other APPID you used. The new tool never
touches iptables.

To opt in, create `hosts/snowfall/steam-sdr.nix` with the following contents.
Replace `"player"` with the account that runs Steam. The host loader picks up
that file automatically. If NixOS warns that the player is missing from
`users.users`, check the spelling. Externally managed accounts work as long
as the account exists when `steam-sdr.socket` starts.

```nix
{
  imports = [ ../../scripts/steam-sdr.nix ];
  services.steam-sdr.player = "player";
}
```

Track the new host file and both sources so the flake can see them. Build,
activate when ready, and run the smoke test as the desktop user.

```sh
git add hosts/snowfall/steam-sdr.nix scripts/steam-sdr.nix scripts/steam-sdr.py
nix build --no-link .#nixosConfigurations.snowfall.config.system.build.toplevel
sudo nixos-rebuild switch --flake .#snowfall
systemctl is-active steam-sdr.socket
steam-sdr run steam-sdr status
```

The smoke test starts a short-lived scope, fetches the live configuration and lists
its rule counters. The socket should stay active. The helper exits when idle.
Restart Steam after the rebuild. Set CS2's Launch Options to the following.

```text
steam-sdr run %command%
```

Keep game arguments after %command%. For another app use APPID=123 before
steam-sdr in both the launch option and terminal commands. Only one simultaneous
launch per user and APPID is supported. Run the game as your normal desktop user.

## Commands

| Command | Effect |
| --- | --- |
| steam-sdr ips | Fetch and print the proposed addresses. No privileges required. |
| steam-sdr status | Show scope status and nft packet and byte counters. |
| steam-sdr refresh | Atomically replace the two address families for a running scope. Resets counters. |
| steam-sdr unblock | Disable filtering for the current session. Works offline. |
| steam-sdr block | Re-enable filtering for a running scope using fresh data. |

The default APPID is 730. The client keeps London (`lhr`) and Madrid (`mad`)
reachable by default. To allow only Madrid, add
`services.steam-sdr.allowedPops = [ "mad" ];` to the host module and rebuild.
After activation, use the updated `steam-sdr refresh` command in a terminal
to apply the change to a running game. Restart Steam before the next launch
because it can keep the previous client's allowlist.

This setting changes only that host's client. An address shared with an allowed
point of presence (POP) stays reachable. The client treats IPv4 addresses and
their IPv4-mapped IPv6 forms as the same destination.

If no allowed POP has a relay in the feed, or if no addresses remain to block,
the client refuses the update. A failed `refresh` in either case leaves the
existing filter in place. To disable filtering for the current session, run
`steam-sdr unblock`.

If more than 4,096 addresses remain after removing duplicates and shared
addresses, `ips` prints the full list and warns on stderr. Launch, `block` and
`refresh` report the same limit and stop before sending the list to the helper.

The client reads `relays[].ipv4` and `relays[].ipv6`, validates the address
family and submits the blocklist. It never resolves DNS names from the feed.
The helper validates the addresses again and creates an nftables set for each
family with addresses to block. SDR_URL can point to an HTTPS feed or a trusted
local file URI.

## Behaviour and diagnostics

- Each launch fetches the feed. A failed launch check stops the game before execution.
  A failed download or invalid feed leaves the installed rules unchanged.
  There is no background download. HTTPS redirects must stay on HTTPS.
- An update is valid for 30 seconds and only for the original game scope.
  The client budgets 29 seconds for preparation and download together, leaving
  one second to submit the addresses. Slow responses cannot extend the deadline.
  A later update, `unblock` or a helper restart cancels a pending update.
  If the helper reports a timeout or verification error, check `steam-sdr status`
  before retrying. The kernel may already have accepted the change.
- The socket accepts requests from the configured desktop account. The helper uses a
  dynamic user with CAP_NET_ADMIN. The game and downloader receive no new capabilities.
  The helper derives the scope from the kernel-reported user ID and the numeric app ID,
  checks the launcher's membership and builds nft commands from validated addresses.
- The helper creates an `inet` table named `steam_sdr_UID_APPID` and records the
  scope inode and a fresh transaction ID in its comment. A refresh reports an
  error if a reload restores the previous transaction before verification.
  On restart the helper recovers only marked tables for the configured account,
  including tables with older inode-only markers. An unrelated table with the
  same name prevents installation. If the table lacks a recognized marker,
  the helper leaves it alone. It may still filter traffic. `status` names the
  table and reports `filtering unknown` even if the scope is inactive.
  `unblock` reports an error until the conflict is resolved.
  A restored table can still filter a relaunched game even if its marker
  names the previous scope's inode. In that case, `status` reports
  `filtering unknown` until cleanup removes the stale table.
  If the table or scope changes while `status` reads counters, it reports
  `filtering unknown` instead of showing counters from a different game.
- While running, the helper periodically checks for restored tables and removes
  a game's table once its scope is empty. If a flush removes the last table
  and no update is pending, the helper can exit even with a populated scope.
  After a later restore, run `steam-sdr status` to wake it and rediscover tables.
  A child that stays alive can delay cleanup. If a reload replaces a table
  during cleanup, the helper checks the scope again and retries once. Further
  replacements wait for the next pass. Explicit `unblock` reports an error
  if the helper cannot verify removal.
- The helper checks a limit of four filtered games per player before and after
  installing a new table. Each game can block up to 4,096 addresses across IPv4
  and IPv6. The helper removes stale tables before refusing a game at the limit.
  If a restore fills the last slot during installation, the helper checks the
  count again before rollback. It removes only the new transaction and only
  if the count still exceeds four. After a timeout or failed readback, the running
  helper retries this check before handling another request. If the helper
  restarts before the retry, it recovers the tables but loses track of which
  transaction to roll back. All five tables can remain active. An external
  restore after verification can also leave more than four active tables.
  The helper keeps active games running and allows refreshes. Exit a game
  or run `steam-sdr unblock` for its APPID to free a slot.
- A refresh checks for an existing table after the download, just before the
  write. If a flush already removed the table, the helper can create it again
  when a slot is free. If the helper finds a marked table, the write must replace
  that exact handle. Losing the handle between the check and the write causes
  the whole refresh to fail. Check `status` before retrying.
- The output rules cover the player's local sockets matching those destinations in the
  scope and its descendants, including non-game helpers launched inside it. Ports are
  unrestricted. No other user's traffic or forwarded traffic is targeted.
- A whole-ruleset flush by an external firewall manager can clear the table. Run
  steam-sdr status and steam-sdr refresh to restore it. Avoid flushing unrelated tables.
- During a match, check steam-sdr status. Nonzero drop counters confirm that packets
  reached a deny rule. Zero can mean the game only tried allowed relays. To inspect
  ownership, run the following while the game is connected.

```sh
sudo ss -uapn --cgroup | grep -Ei 'steam|cs2'
systemctl --user status steam-sdr-730.scope
journalctl -b -u steam-sdr.service --no-pager
```

A relay socket created by the main Steam client outside the game scope is unaffected.
A relay location does not determine the match server's location. This module expects
the standard systemd user hierarchy under user.slice, cgroups v2 and nft_socket support.
A custom kernel must include `CONFIG_NF_TABLES`, `CONFIG_NFT_SOCKET` and
`CONFIG_SOCK_CGROUP_DATA`. Enable IPv6 support (`CONFIG_IPV6`) and
`CONFIG_NF_TABLES_INET=y` as well. The helper always creates an `inet` table,
even when the blocklist contains only IPv4 addresses.

If the game cannot start, run the smoke test in a terminal to see the error.
Removing the launch option restores normal launches.

## Changing players or removing the module

Before changing `services.steam-sdr.player`, changing the player's UID or
removing the module, have the outgoing player run `APPID=730 steam-sdr unblock`
for CS2 and repeat with **each other active APPID**. Confirm each command
succeeds, then exit every filtered game and remove its Steam launch option.
Keep the helper installed and configured for the outgoing player until then.
A helper running for a different UID cannot recover the old player's tables.

If `unblock` reports an unmarked table, pause the change. Have the firewall
administrator identify its owner and resolve the name conflict. Do not delete
a table based on its name alone. Retry `unblock` for that APPID and confirm it
succeeds before proceeding.

### Switch players or change a UID

After cleanup, stop both units before changing the account. Update the player
setting or UID, rebuild and activate. A switch alone can leave the old socket
owner in place, especially when only the numeric UID changes. The helper reads
the accepted UID from that socket.

```sh
sudo systemctl stop steam-sdr.socket steam-sdr.service
# Apply the player or UID change, then rebuild.
sudo nixos-rebuild switch --flake .#snowfall
sudo systemctl restart steam-sdr.socket
systemctl is-active steam-sdr.socket
stat -c '%u' /run/steam-sdr.sock
id -u player
```

Replace `player` with the intended account. Both numeric IDs must match the
intended UID. If they differ, stop both units and correct the configuration
before continuing. A reboot after the switch also recreates the socket.
Log into a fresh desktop session as the intended player and rerun the smoke
test with `steam-sdr run steam-sdr status` before restoring launch options.

### Remove the module

To uninstall, remove the opt-in file `hosts/snowfall/steam-sdr.nix` and rebuild.
Leave the shared `scripts/` directory in place.
