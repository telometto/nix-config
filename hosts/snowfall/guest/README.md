# Guest access on Snowfall

Snowfall's `sys.users.guest.enable` switch lives in [default.nix](default.nix).
It defaults to true on Snowfall only. Guest is a shared, persistent profile.
Anyone who can operate the login screen, including an authorized RustDesk
operator, can open it. Lock or log out of your own session before handing over
the keyboard. Sign out of Steam, websites and other apps after each visitor.
Logging out of Plasma preserves downloads, browser cookies and app sessions.

## Before the first switch

- Check the [human SSH policy](../../../docs/sandfly.md#policy-prerequisite).
  [Tailscale SSH](https://tailscale.com/docs/features/tailscale-ssh) must
  exclude `guest` on Snowfall, including through `autogroup:nonroot` or
  wildcard rules. OpenSSH's `DenyUsers` cannot enforce the tailnet policy.
- Reserve UID and GID 1666 for Guest, even when disabled. Check that
  `/home/guest`, `/srv/guest-steam` and the personal drive's
  `.snowfall-guest` directory are unused on first setup.
- Review pending edits to Snowfall and use the normal reviewed host build
  and switch procedure. The configuration changes the next generation only.

## Prepare games

1. Check `systemctl status snowfall-guest.service`. Expect `active (exited)`.
   If setup fails, the guest login exception stays unavailable. Check
   `journalctl -b -u snowfall-guest.service` before retrying.

1. Exit Steam completely and make sure Guest is logged out. Run from your
   administrator account.

   ```sh
   sudo systemctl start snowfall-guest-seed.service
   journalctl -b -u snowfall-guest-seed.service --no-pager
   ```

1. Choose Guest and Plasma in SDDM, leave the password empty and press Enter.
   In Steam, sign into a visitor's own account. Under **Settings → Storage**,
   add the existing folder `/srv/guest-steam` and make it the default library.
   Check game licenses and verify files in Steam if needed. Quit your own
   Steam client before visitors play.

The manual service reads complete Steam installations from
`/run/media/zeno/personal/SteamLibrary/steamapps/common` on the second NVMe.
It uses [Btrfs reflinks](https://btrfs.readthedocs.io/en/latest/Reflink.html)
and writes independent files under `.snowfall-guest/SteamLibrary`. It skips
existing guest games, even if the owner's version is newer. Run it again to
pick up new titles. Steam handles subsequent updates separately. New downloads,
updates and local saves consume disk space. There is no per-guest quota.

The copier skips links inside a game, incomplete source installs, Proton
prefixes, Workshop content, Steam account settings and common save paths.
Some games keep personal files, mods or unusual save formats inside their
installation directory. Review those before seeding.

The copier scans source `appmanifest_*.acf` files. It ignores game directories
without a source manifest. If there are no source manifests, it succeeds
without printing anything, even if the source has no `common` directory.
For a missing title, first check that the source manifest exists and Steam
reports the install as complete.

For each complete source install, the copier checks the guest library. A
guest manifest must describe a complete install with its own directory.
If a matching guest directory exists without its manifest, the copier reports
an error and leaves the directory alone. When copying a new title, a missing
or symlinked source installation directory, unreadable files or unsupported
reflinks also cause errors. The copier continues with other games and exits 1
if any game failed. The service then shows as failed even if other games
were seeded successfully.

Keep Guest logged out and Steam closed throughout the run. Seeding stops
if a process check fails. The copier publishes the game and manifest in
separate steps without overwriting competing files. It checks the game
directory's identity before and after publishing the manifest. A concurrent
move or replacement can still leave a manifest without its intended game,
even after the final check. If the copier detects this, it reports failure
and leaves the published files for inspection.

If manifest publication fails, the copier keeps or tries to restore the
game when it sees a competing manifest or detects edits. Otherwise it
moves the copy aside for a retry. Another process may still write to the
copy, so the copier preserves it. Check the journal for a `*.recovery` path
under `steamapps`, including when restoration was blocked.
Retried installs leave recovery copies on disk. Check them for
saves or other edits before removing them. Use Guest's Steam client to repair
or install failed titles. Never change permissions recursively on the
personal drive.

## Verify before handing over

- Run `id guest` and `sudo -l -U guest`. Expect only the guest group and no
  sudo privileges. Confirm that your own login still asks for authentication.
- From Guest, confirm that Dolphin cannot open `/home/zeno`,
  `/run/media/zeno/personal`, `/run/media/zeno/samsung`, `/mnt/media` or
  `/mnt/backups`. Check that `/srv/guest-steam` is writable.
- Confirm Firefox, Steam, a game, audio, screen unlock and logout work. Check
  that a known private management address fails to open from Guest.

Storage isolation uses a deny entry for Guest alone on `/run/media/zeno`
and `/mnt`. It leaves library ownership and network share permissions intact.
Keep `/home/zeno` at mode `0700`. The independent nftables table filters
Guest's own IP sockets, including local addresses, private networks and the
Tailscale interface. It allows the DNS stub and Steam's local TCP port 27060.
Public internet services, shared system services and other world-readable
files remain available. This is a normal desktop account without content
filtering or a VM sandbox.

## Disable after the visit

Log Guest out completely. Set `sys.users.guest.enable = lib.mkDefault false;`
in [default.nix](default.nix), then apply the reviewed configuration. The
home and library remain on disk. If guest processes remain or the process
check fails during stop, the guard keeps the storage and firewall protections
in place. With Guest disabled, reboot clears the bind mount, the nftables
table and the ACL on the temporary directory under `/run`. The ACL on
`/mnt` can persist on the root filesystem. After disabling Guest, check
`getfacl -cpn /mnt` for `user:1666:---`, even after a reboot. Keep UID 1666
reserved. A later clean start and stop uses the saved record in
`/var/lib/snowfall-guest` to restore Guest's previous access.

## Test without private inputs

The `snowfall-guest` CI check evaluates the public Nix fixture and runs the
Python suite with `--portable`, skipping the two tests that need real reflinks.
It also boots a disposable NixOS VM to test the guard lifecycle, firewall
reloads, process checks and the seed service on synthetic Btrfs data.
The evaluation below checks the fixture without booting the VM.

Run the following checks from the repository root on Linux with the locked
Nixpkgs source cached.
The second check needs a writable Btrfs checkout and Python 3.12 or newer
for `fcntl.FICLONE`. Make sure `python3 -I -c 'import vdf'` succeeds in the
same environment.

```sh
(
  nix eval --offline --impure --json --file tests/snowfall-guest.nix >/dev/null || exit $?
  scratch=$(mktemp -d "$PWD/.guest-test.XXXXXXXX") || exit $?
  trap 'rmdir "$scratch"' EXIT
  TMPDIR="$scratch" python3 -I tests/snowfall_guest_seed.py -v || exit $?
)
```
