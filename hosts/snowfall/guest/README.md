# Guest access on Snowfall

Snowfall's `sys.users.guest.enable` switch lives in [default.nix](default.nix).
It defaults to true on Snowfall only. Anyone who can operate the login
screen, including an authorized RustDesk operator, can start a visit.
Lock or log out of your own session before handing over the keyboard.

**Guest is one shared, persistent account.** Anyone with login screen access
can unlock it, read its files, use signed-in accounts and change what runs
at the next login. A notice at graphical login reminds visitors to avoid
sensitive information and sign out of apps before leaving. Only use Guest
with people you trust to share that desktop. Never sign in to your own
private accounts from Guest.

Choose **Switch User** to leave applications running. Return to Guest and
submit an empty password if prompted. Your own desktop still requires
authentication. Logging Guest out closes applications and clears temporary
files. Settings, saves, downloads, game updates and remembered Steam or
browser sessions persist, including across reboots. Steam may still request
authentication. Allow logind to finish cleanup before logging in again or
resetting Guest. In the VM this took about 10 seconds.

## Before the first switch

- Check the [human SSH policy](../../../docs/sandfly.md#policy-prerequisite).
  [Tailscale SSH](https://tailscale.com/docs/features/tailscale-ssh) must
  exclude `guest` and `guest-seed` on Snowfall, including through
  `autogroup:nonroot` or wildcard rules. OpenSSH's `DenyUsers` cannot enforce the tailnet policy.
- Reserve UID and GID 1666 for Guest, even when disabled. Check that
  `/home/snowfall-guest`, `/srv/guest-steam`, `/srv/guest-seed` and the
  personal drive's `.snowfall-guest` directory are unused on first setup.
  The guard refuses to start if a previous `/home/guest` exists. Archive
  any legacy profile privately before switching. The service does not
  delete or migrate it or an old `.snowfall-guest/SteamLibrary` directory.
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

1. Choose Guest and Plasma in Plasma Login Manager (Snowfall's default) or
   SDDM. Leave the password empty and press Enter if prompted.
   In Steam, sign into a visitor's own account. Under **Settings → Storage**,
   add the existing folder `/srv/guest-steam` and make it the default library.
   Check game licenses and verify files in Steam if needed. Quit your own
   Steam client before visitors play.

The manual service reads complete Steam installations from
`/run/media/zeno/personal/SteamLibrary/steamapps/common` on the second NVMe.
The locked `guest-seed` system account creates independent
[Btrfs reflinks](https://btrfs.readthedocs.io/en/latest/Reflink.html)
under `.snowfall-guest/SeedLibrary`, mounted at `/srv/guest-seed`. It skips
existing titles even when the owner's version is newer. Run it again to
pick up new titles. Only the copier receives the private source bind.
Guest can modify games without changing the reusable copy or the owner's
installation. The shared library provides files only. Each Steam account
still needs permission to play each game.

## Storage limits

Each login gets a private mount namespace shared with the guest user
manager. The following options control the limits in MiB.

| Option | Default | What counts |
| --- | ---: | --- |
| `sys.users.guest.homeMiB` | 32768 (32 GiB) | Persistent Guest home |
| `sys.users.guest.tmpMiB` | 8192 (8 GiB) | Shared tmpfs for `/tmp`, `/var/tmp` and `/dev/shm` |
| `sys.users.guest.gamesMiB` | 262144 (256 GiB) | Persistent additions and changes under `/srv/guest-steam` |

The first login creates two sparse ext4 images under the personal drive's
root-only `.snowfall-guest` directory. The game image holds the writable
OverlayFS layer. Writing a seeded file can copy the whole file into this
layer. The game limit is capped at half the available space after allowing
for the home size. A cap below 32 MiB prevents creation. Filesystem overhead
reduces usable space. Sparse files do not reserve free space. Monitor the
drive as other applications and the seed library consume space too.

Home and game limits apply at creation. Changing them leaves existing
images intact until an administrator resets Guest. The temporary limit
applies at each new login.

## Seeding and recovery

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

Keep Guest logged out and Steam closed throughout the run. The service
checks for guest processes and the owner's Steam client once before copying.
If either is running or the check fails, seeding cannot start. Reopening
Steam during copying will not stop the copier.

The copier publishes the game and manifest in separate steps without
overwriting competing files. It checks the game directory's identity before
and after publishing the manifest. A concurrent move or replacement can
still leave a manifest without its intended game, even after the final
check. If the copier detects this, it reports failure
and leaves the published files for inspection.

If manifest publication fails, the copier keeps or tries to restore the
game when it sees a competing manifest or detects edits. Otherwise it
moves the copy aside for a retry. Another process may still write to the
copy, so the copier preserves it. Check the journal for a `*.recovery` path
under `steamapps`, including when restoration was blocked.
Retried installs leave recovery copies on disk. Check them for
saves or other edits before removing them. Repairs made inside Guest
last until reset and leave the seed unchanged. Never change permissions
recursively on the personal drive.

## Verify before handing over

- Run `id guest` and `sudo -l -U guest`. Expect only the guest group and no
  sudo privileges. Confirm that your own login still asks for authentication.
- Check `loginctl show-user guest -p Linger` while Guest is signed in. Expect
  `Linger=no`. Guest must be unable to run `loginctl enable-linger` successfully.
- From Guest, confirm that Dolphin cannot open `/home/zeno`,
  `/run/media/zeno/personal`, `/run/media/zeno/samsung`, `/mnt/media` or
  `/mnt/backups`. Check that `/srv/guest-steam` is writable.
- Confirm the shared-account notice appears only for Guest. Test Firefox,
  Steam, a game and audio. Lock Guest and unlock with an empty password.
  Switch to your own account and back. Confirm the running session resumes.
  Log out and back in. A file in the guest home should remain and a file
  in the guest session's `/tmp` should disappear.
- Confirm that a known private management address fails to open and that
  Guest cannot use the Nix daemon or Tailscale LocalAPI.

Storage isolation uses a deny entry for Guest alone on `/run/media/zeno`
and `/mnt`. It leaves library ownership and network share permissions intact.
Keep `/home/zeno` at mode `0700`. The independent nftables table filters
Guest's own IP sockets, including local addresses, private networks and the
Tailscale interface. It allows the DNS stub and Steam's local TCP port 27060.
The Nix daemon allows declared accounts except Guest and the seed account.
An ACL on the Tailscale socket directory denies Guest access to the local
daemon, including after a restart. The system bus denies Guest calls to
BlueZ, including pairing and trusting new Bluetooth devices. Public internet
services and world-readable files remain available. This is a normal desktop account without content
filtering or a VM sandbox.

The guest user manager requires a successful guard start. Only the selected
greeter and KDE screen locker allow passwordless Guest authentication.
The greeter and user manager check readiness again when opening a guest session. A session
that has passed this check holds a shared lock until its PAM transaction
ends. During seeding, new guest sessions are blocked. If an existing session
holds the lock, seeding fails and guard shutdown keeps the protections.

## Reset or disable Guest

**Both actions delete the entire managed Guest home and all Guest game
changes**, including local saves, downloads, remembered accounts and games
installed by Guest. Finish cloud sync and save anything worth keeping
before logging Guest out. Neither action touches the owner's library,
the reusable seed, unrelated files, legacy profiles or backups.

- To start fresh while keeping Guest enabled, run
  `sudo systemctl start snowfall-guest-reset.service` after logout.
  The next login creates a clean profile. Add the seeded library in Steam
  again.
- To disable Guest, set `sys.users.guest.enable = lib.mkDefault false;`
  in [default.nix](default.nix) and apply the reviewed configuration.
  Check `journalctl -b -u snowfall-guest-purge.service`. The disabled
  configuration also attempts cleanup at boot while a profile record exists.

Cleanup checks that Guest is idle and both unmounted images match
`/var/lib/snowfall-guest/profile.id`. If blocked, check the journal and
retry the corresponding unit after logout. A missing record leaves files
untouched. If setup was interrupted or the disk or images changed, inspect
the files manually before re-enabling. Re-enabling alone does not erase data.

If a session is starting, guest processes
remain or a check fails during stop, the guard keeps the storage and firewall
protections in place. With Guest disabled, reboot clears the bind mount,
the nftables table and temporary ACLs under `/run`. The ACL on
`/mnt` can persist on the root filesystem. After disabling Guest, check
`getfacl -cpn /mnt` for `user:1666:---`, even after a reboot. Keep UID 1666
reserved. A later clean start and stop uses the saved record in
`/var/lib/snowfall-guest` to restore Guest's previous access.

## Test without private inputs

The `snowfall-guest` CI check evaluates the public Nix fixture and runs the
Python suite with `--portable`, skipping the two tests that need real reflinks.
It also boots a disposable NixOS VM to test the guard lifecycle, linger policy,
paused PAM sessions, private and Tailscale interface filtering, firewall
reloads, daemon access, the BlueZ bus policy, Steam seeding on synthetic
Btrfs data, persistence, storage limits, reset and disabled cleanup. Verify graphical sign-in
and lock behavior on the actual desktop before handing it over.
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
