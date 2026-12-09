# Online accounts on Snowfall

Snowfall enables `hm.accounts.online` for `zeno`: a separate Thunderbird profile
for mail, Google calendars and discovered Google address books, plus Proton Mail
Bridge and its setup GUI. Native Google Drive access is configured separately
through KDE; see [Google Drive on Snowfall](how-to-google-drive.md).

## Account privacy

Addresses, sender names, login names and address-book URLs live in the private
`nix-secrets` checkout, in `vars/online-accounts.json`. Its `vars/vars.nix` imports
that JSON as `VARS.onlineAccounts`. The public override reads only the entry for
the active user. Keep account labels such as `gmail-1` stable: Home Manager uses
them to derive Thunderbird's account IDs.

This keeps identities out of the public source repository. These values still
enter generated Thunderbird settings in the Nix store, which is readable by
other local users and build machines. Build outputs and Nix caches need the
same privacy consideration; a private input is not runtime secret storage.
See the [Nix manual on secrets](https://releases.nixos.org/nix/nix-2.35.1/manual/store/secrets.html).

Passwords and OAuth tokens are never account-inventory fields. Thunderbird
handles provider sign-in and stores tokens locally; Proton Bridge uses its
local credential store. SOPS is appropriate for applications that read runtime
secret files or commands. Home Manager's account `address` is an evaluation-time
string, so supplying a SOPS file path there would configure the path as the
address. Thunderbird does not consume the account `passwordCommand` option.
Do not decrypt passwords during Nix evaluation.

The Thunderbird/Bridge setup needs no new SOPS secrets. KDE Google Drive needs
one additional encrypted provider definition: `accounts/google-drive/provider`.
See the [Drive setup guide](how-to-google-drive.md#required-sops-secrets).

If identities must also stay out of build outputs and caches, use runtime-only
account setup or application-specific runtime templates instead of the native
Home Manager account definitions used here.

## Private inventory

The inventory has five Gmail slots, one Microsoft work slot, two Microsoft
personal slots and one Proton Mail slot. Existing Gmail identities and their
discovered address-book URLs were copied locally from the old Thunderbird
profile. No passwords or tokens were copied.

The shape is:

```json
{
  "zeno": {
    "defaultRealName": "Example User",
    "accounts": {
      "gmail-1": {
        "provider": "gmail",
        "address": "example@example.invalid",
        "primary": true
      },
      "microsoft-work": {
        "provider": "microsoft-work",
        "address": null
      }
    }
  }
}
```

Each account accepts `provider`, `address`, `realName`, `userName`, `primary`,
`calendar`, `contacts` and `carddavUrl`. Supported providers are `gmail`,
`microsoft-work`, `microsoft-personal` and `protonmail`. A null address omits
that slot from generated settings; previously used slots require the
[removal procedure](#remove-an-account-calendar-or-address-book) below.
`userName` defaults to the address; set it separately when
a Microsoft work login differs from the mailbox address. With no explicit
primary, the first configured label becomes the default sending account.

Declare mailboxes for this managed profile in the inventory. While any declared
mailbox remains, Home Manager reapplies the declared mail-account and SMTP-server
lists at every startup. A mailbox added only through Thunderbird's UI can
disappear from the active account list on reopening; this does not mean its
local mail files or remote data were deleted. Use an ordinary Thunderbird
profile for mailboxes managed only through the UI. Manually added calendars
and address books use separate registrations and can coexist in this profile.

Google primary calendars are configured automatically. The module binds each
calendar's invitation identity to its matching Gmail mailbox, independently of
the default sending account. Address-book collection
URLs must be discovered first, as required by [Google's CardDAV guide](https://developers.google.com/people/carddav).
For a new Gmail account, use Thunderbird's **Address Book → New Address Book →
Add CardDAV Address Book**, enter its address and use
`https://www.googleapis.com/.well-known/carddav` for discovery. Complete Google
sign-in. Add the discovered collection URL as that account's private
`carddavUrl` if it should be recreated declaratively. The URL is available in
Thunderbird's Config Editor under the address book's `carddav.url` preference.
If moving a newly added book into declarative configuration, remove its temporary
manual registration before applying that declaration, so the same remote book
does not appear twice. Keep the contacts themselves on Google. Books already
declared by Home Manager do not need a second manual registration.

Setting `calendar` or `contacts` to false stops declaring that Google feature.
It does not remove an existing registration or stop its synchronization; use
the removal procedure below for a previously used calendar or address book.
Additional Google calendars can be added in Thunderbird; the module declares
only each account's primary calendar.

## Remove an account, calendar or address book

Home Manager provisions registrations through `user.js`. Thunderbird saves
them in its mutable `prefs.js`; omitting a preference from the next `user.js`
does not erase the saved value. This also applies when removing or renaming
an inventory label, setting `carddavUrl` to null, removing the last mailbox,
or disabling `hm.accounts.online` entirely. Those changes alone do not
reliably stop existing connections or synchronization.

For a previously used entry, remove its registration in Thunderbird **before
applying the declaration change**:

1. Finish synchronization and export any messages, events or contacts that
   exist only locally. Quit Thunderbird and back up the managed profile
   before removing registrations. Keep that backup until the result is
   verified.

1. Open **Thunderbird (Online Accounts)** with the current declarations still
   applied. Identify only the entries being retired by their inventory label
   and address or remote URL. Leave other declared mailboxes and unrelated
   calendars and address books alone.

1. Remove the selected registrations:

   - Mail: in **Account Settings**, select the mailbox and use **Remove
     Account** (under **Account Actions** where present). Leave **Remove
     message data** unchecked to retain local mail files. If the dialog offers
     removal of related calendars or address books, leave those unchecked and
     remove their registrations individually as described below.
   - Calendar: in the Calendar tab, right-click that remote calendar and
     choose **Unsubscribe Calendar**. Unsubscribe the connection; keep the
     calendar and its events on Google. If this is Thunderbird's last calendar
     and removal is unavailable, create an empty local calendar first, then
     unsubscribe the remote one.
   - Contacts: in Address Book, right-click that CardDAV book and choose
     **Delete Address Book**. Remove the local book registration, not
     individual contacts; keep the contacts on Google and the local export
     from step 1. Thunderbird may remove the book's local cache.

1. Fully quit Thunderbird so it saves the removals. Do not reopen the managed
   profile while the old declarations are still applied: they would recreate
   the registrations at startup.

1. Change the private inventory: set the address to null or remove the slot
   for a mailbox, or set `calendar`/`contacts` to false for a single feature.
   Retire the mailbox's calendar and address book too when removing its whole
   slot. Publish any private prerequisite, then build and apply the updated
   configuration through the normal separately authorized deployment process
   while Thunderbird remains closed.

1. Reopen the managed profile and verify the selected registrations are gone,
   other declared mailboxes and unrelated calendars/address books remain,
   and the remote data and local mail files are intact. To restore a managed
   entry later, re-enable its declaration using
   the same stable label, apply the configuration while Thunderbird is closed,
   and reopen it. Provider sign-in may be required again.

If the declaration was already removed, open the managed profile and remove
the remaining registration there, then quit and reopen to verify it stays
removed. If the module was disabled entirely, launch Thunderbird explicitly
with `--no-remote --profile ~/.thunderbird/online-accounts` to reach that
profile. Do not clear `prefs.js`, delete the profile, or delete local mail
directories to unregister an entry.

See [Thunderbird account settings](https://support.mozilla.org/en-US/kb/configuration-options-accounts)
and Mozilla's [calendar unsubscribe guidance](https://support.mozilla.org/en-US/questions/1570594).

## Validate and publish in order

The deployment flake still references its locked remote `nix-secrets` revision.
When changing the inventory, publish the private inventory and its VARS import
first. If the current pin does not include that change, update only that input
in this repository:

```bash
nix flake update nix-secrets
```

Do not copy the private JSON into this public repository. Before deployment,
build Snowfall using the normal build-only command. Activation and the initial
provider sign-ins are separate steps; preparing this configuration does not
perform either.

The focused check uses public fixtures and no personal data:

```bash
nix build .#checks.x86_64-linux.online-accounts
```

For an offline public-only evaluation without the deployment flake or its
private input, use the command in `tests/online-accounts.nix`.

## First use after activation

Open **Thunderbird (Online Accounts)** from the application menu. Its dedicated
`~/.thunderbird/online-accounts` directory holds the managed accounts. The
ordinary Thunderbird launcher and existing `profiles.ini` are preserved.
Existing messages and local sign-in data are not copied or removed.

For Google and Microsoft mail, complete the provider's OAuth sign-in prompts.
Google calendars and address books may request their own permissions. Microsoft
personal accounts may require enabling IMAP in Outlook's web settings. The work
account requires the employer's tenant to permit Thunderbird and IMAP/SMTP;
its login cannot be verified from source configuration alone.

Thunderbird's native Exchange/Graph support currently covers email, with
calendar and address-book support still pending. This module configures
Microsoft mail through IMAP/SMTP with OAuth, and leaves Microsoft calendar and
contacts in their existing apps or web UI. See [Thunderbird's Microsoft support](https://support.mozilla.org/en-US/kb/thunderbird-and-exchange)
and [Microsoft's Outlook settings](https://support.microsoft.com/en-us/outlook/pop-imap-and-smtp-settings-for-outlook-com).

For Proton Mail:

1. Stop the background service while performing initial GUI setup:

   ```bash
   systemctl --user stop protonmail-bridge.service
   ```

1. Open **Proton Mail Bridge**, sign in and unlock the desktop's Secret Service
   wallet when prompted. A paid Proton Mail plan is required. The GUI's mailbox
   settings show the generated local username, password, ports and TLS options.

1. Match the local ports to the declared defaults: IMAP `127.0.0.1:1143`, SMTP
   `127.0.0.1:1025`, both using STARTTLS. If Bridge uses different ports, set
   `hm.accounts.online.protonBridge.imapPort` and `smtpPort` accordingly.

1. In Thunderbird, use Bridge's generated password for the Proton account,
   rather than the Proton account password. Complete the local certificate
   confirmation described in [Proton's Thunderbird setup guide](https://proton.me/support/protonmail-bridge-clients-windows-thunderbird).
   Do not disable TLS verification globally.

1. Fully quit the GUI, then start the background service:

   ```bash
   systemctl --user start protonmail-bridge.service
   ```

Bridge provides email access; it does not configure Proton calendars or
contacts. See [Proton Mail Bridge for Linux](https://proton.me/support/bridge-for-linux).

Verify sending and receiving for each mailbox, Google calendar sync, and each
discovered Google address book. Inspect Bridge without printing credentials:

```bash
systemctl --user status protonmail-bridge.service
journalctl --user -u protonmail-bridge.service
```
