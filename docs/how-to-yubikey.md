# Use a YubiKey on Snowfall

Snowfall enables `sys.hardware.yubikey` and opts into two local uses. Boot
and initial login work without the key.

| Action | With the enrolled key | Without the key |
| --- | --- | --- |
| Initial Plasma login | Account password | Account password |
| Unlock an existing session | Select **Universal 2 Factor** and touch the key if device policy allows it | Select **Password** |
| Authenticate a fresh `sudo` request | FIDO2 PIN and touch | Account password |

**Take the key with you when leaving the computer.** Anyone who can touch a
connected key can unlock the existing session. The account password remains
an alternative for both local uses.

## Enroll locally

1. On first enable, reboot into the new generation and log in with your
   password. Snowfall keeps the systemd user manager running across logout,
   so signing out alone can leave the Plasma locker without the new
   `yubikey-pam` group. Keep a second logged-in session open while testing.
   With the key unplugged, verify `sudo -k -v` and password screen unlock first.
1. Connect just the intended key over USB. Run `ykman info` and
   `ykman fido info` locally. Touch-only unlock requires a key that permits
   authentication without user verification. If **Always Require UV** is on
   or the [device policy](https://docs.yubico.com/hardware/yubikey/yk-tech-manual/yk5-apps-fido.html#always-require-user-verification)
   otherwise requires verification, keep that policy and choose **Password**
   in Plasma. If no FIDO2 PIN exists, set one interactively
   with [`ykman fido access change-pin`](https://docs.yubico.com/software/yubikey/tools/ykman/FIDO_Commands.html).
   Keep an existing PIN. Resetting FIDO invalidates existing FIDO credentials.
1. Run this block as your regular desktop user on Snowfall. The first sudo
   prompt uses your account password. Enrollment may also request the FIDO2
   PIN. Touch the key when it flashes.

```bash
(
  file=/var/lib/yubikey/u2f_keys
  sudo -v || exit 1
  if sudo test -e "$file"; then
    echo "An enrollment already exists. Leaving it unchanged." >&2
    exit 1
  fi
  mapping=$(pamu2fcfg -o pam://snowfall) || exit 1
  test -n "$mapping" || exit 1
  printf '%s\n' "$mapping" | sudo /bin/sh -eu -c '
    file=$1
    stage=$(mktemp "$file.XXXXXXXX")
    cleanup() { rm -f -- "$stage"; }
    trap cleanup EXIT
    cat > "$stage"
    test -s "$stage"
    chgrp yubikey-pam "$stage"
    chmod 0640 "$stage"
    if ! ln -T "$stage" "$file"; then
      echo "Enrollment failed. Check for an existing mapping before retrying." >&2
      exit 1
    fi
  ' sh "$file"
)
```

Use the default non-resident credential. The [enrollment flags](https://developers.yubico.com/pam-u2f/Manuals/pamu2fcfg.1.html)
can impose extra requirements on both services. Here each [PAM service](https://developers.yubico.com/pam-u2f/Manuals/pam_u2f.8.html)
sets its own PIN policy. The unprivileged screen locker needs group read access.
Only root should be able to change the mapping or its parent directory.
Keep the mapping local and out of Git.

## Verify both paths

- With the key inserted, run `sudo -k -v`. Verify that it requests the
  **FIDO2 PIN and touch**. Unplug the key and repeat to verify password access.
  If you prefer your password, unplug before starting sudo. Never enter
  the account password at a FIDO PIN prompt.
- If the key permits touch-only unlock, lock with Meta+L, choose
  **Universal 2 Factor**, then touch the flashing key.
  Lock again, remove the key and choose **Password**. Plasma can remember
  the last successful method. If the key option is missing, check for a
  per-user `[Authenticators]` override in `~/.config/kscreenlockerrc`.
- Log in normally and confirm KWallet and automatic SSH key loading still work.
  SSH identities, Git signing, disk unlock and OpenPGP key material are unchanged.

## Use other features

Register a hardware security key or passkey in each site's security settings
and keep a separate recovery method. Open **Yubico Authenticator** to add
OATH/TOTP accounts. These registrations are independent of local PAM enrollment.

To check OpenPGP, run `gpg --card-status` locally. GnuPG uses PC/SC through
`scdaemon`. If another app cannot access the card, close applications using
the card and run `gpgconf --kill scdaemon` to release it. The next GPG card
operation restarts the daemon.

## Recover or replace the key

Unplug it and use your password. Revoke this single-key enrollment by moving
the active mapping aside. GNU `mv` keeps earlier backups under numbered names.

```bash
sudo /bin/sh -eu -c '
  file=/var/lib/yubikey/u2f_keys
  mv -T --backup=numbered "$file" "$file.revoked"
  if test -e "$file" || test -L "$file"; then
    echo "The active mapping path still exists." >&2
    exit 1
  fi
  echo "The active mapping has been removed."
'
```

If the command fails, stop and check the active path before proceeding.
Password fallback works even with an active mapping, so it cannot confirm
revocation. After a successful move, verify password access, then enroll
the replacement.
Revoke the lost key separately with each online service where it was registered.

To disable only local key authentication, turn off `sudo` and `kdeUnlock` under
`sys.hardware.yubikey` and rebuild. Disabling the module leaves the local
mapping intact. Re-enabling it can restore access for a previously enrolled key.
