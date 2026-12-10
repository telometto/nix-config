# Google Drive in KDE on Snowfall

The system KDE module installs `kaccounts-integration`, `kaccounts-providers`
and `kio-gdrive` for every KDE host, along with a Qt6 SignOn runtime with OAuth2.
Accounts and credentials belong to each
desktop user. Snowfall reads `VARS.onlineAccounts.zeno.googleDrive.enable` to
enable the private provider for `zeno`. This defaults to false until the client
credentials are ready; the system-wide packages are installed independently.

## Local authentication runtime

The locked SignOn package alone has no OAuth2 plugin, so personal Google client
credentials cannot make that package authenticate. The KDE module installs the
[local SignOn package](../packages/kde-signon/README.md), combining the compatible
Qt6 OAuth2 plugin, authentication UI and daemon wrappers. The D-Bus service
launches the wrapped daemon with its plugin directory configured; its package
priority also preserves that service when an unwrapped SignOn package is present.

The public Drive check loads `oauth2` and its `web_server` mechanism, retains a
working `password` method, and checks the selected daemon/UI activation paths.
These are local runtime dependency checks. They do not perform Google sign-in
or establish that Google accepts this embedded-browser flow and client policy.

## Why a private OAuth client is needed

KDE documents that its shared Google client is not authorized for the Drive
API. Installing KIO GDrive alone does not fix that upstream restriction.
See the [KDE KIO GDrive status](https://community.kde.org/KIO_GDrive).

This configuration uses your own Google Desktop OAuth client with the native
KIO worker. It requests Drive access and the email/profile information KDE
needs to identify the signed-in account. Thunderbird keeps its own OAuth
clients and sign-in state. No Google passwords are configured declaratively.

The complete provider XML is one SOPS secret. At login, sops-nix links it to
`$XDG_DATA_HOME/accounts/providers/google.provider`, which libaccounts-glib
checks before the packaged system provider. Neither private client credential
is embedded in a Nix string, generated store file or public repository.

This is an upstream workaround using your own client credentials. A real
Google sign-in, Drive listing and token renewal remain live acceptance checks;
source validation alone cannot establish that Google permits your client.

## Required SOPS secrets

| Secret key | Value | Scope |
|-----------|-------|-------|
| `accounts/google-drive/provider` | Complete provider XML generated from your Google Desktop OAuth client JSON | Snowfall's `zeno` user |

That is the only new secret for Drive. One client can be authorized separately
for all five personal Google accounts; each account gets its own local tokens.
Google/Microsoft Thunderbird sign-ins and Proton Bridge still require no SOPS
password or token entries.

The default secret source is the private `nix-secrets/secrets/secrets.yaml`.
`hm.accounts.googleDrive.providerSopsSecret` can select another key. The
decrypted provider is readable only by the user (`0400`).

## Create the Google client

Use [Google Cloud Console](https://console.cloud.google.com/) with your own
Google account:

1. Select or create a project, then enable **Google Drive API** in the API
   Library.

1. Configure Google Auth Platform branding and an **External** audience for
   personal Gmail accounts. While testing, add all five accounts as test users.

1. Add these scopes under **Data Access**:

   ```text
   https://www.googleapis.com/auth/userinfo.email
   https://www.googleapis.com/auth/userinfo.profile
   https://www.googleapis.com/auth/drive
   ```

1. Create an OAuth client with application type **Desktop app** and download
   its JSON. Keep that file outside this public repository. The generator
   expects the `installed` JSON object, rather than a Web application client.

1. For long-lived use, review the app's **Audience / Publishing status**.
   External apps left in Testing have short-lived grants, commonly seven days.
   Use In production for continuing personal use when Google allows it. Google
   may show an unverified-app notice for your personal client; review the app
   identity and requested scopes yourself.

Google documents the [desktop OAuth flow](https://developers.google.com/identity/protocols/oauth2/native-app).
The [Google API verification exceptions](https://support.google.com/cloud/answer/13464321)
and [OAuth publishing guidance](https://rclone.org/drive/#making-your-own-client-id)
explain personal-use and Testing restrictions. No cloud resources, billing
settings or app publishing are changed by this repository.

## Generate and encrypt the provider before activation

The helper reads the downloaded JSON and the packaged KDE XML. It escapes XML
values, preserves the packaged authentication flow, keeps the provider ID
`google` required by KIO GDrive, and limits scopes to those listed above.
Its output is a JSON-encoded XML string for `sops set --value-file`, written
with mode `0600`. It writes and closes a private temporary file before publishing
the final path with an atomic hard link. The output directory must support hard
links; use a local scratch directory for the command below. Existing files and
symlinks are preserved, and failed writes leave no partial file at the output path.
It prints no credentials.

From this repository, prepare a temporary directory and the exact provider
template from the locked public Nixpkgs input. This works before the KDE
packages have been activated and does not need the private flake input:

```bash
drive_scratch=$(mktemp -d)
drive_provider_source=$(nix build --impure --no-link --print-out-paths --expr '
  let
    lock = builtins.fromJSON (builtins.readFile ./flake.lock);
    source = builtins.fetchTree lock.nodes.${lock.nodes.${lock.root}.inputs.nixpkgs}.locked;
  in (import source { system = builtins.currentSystem; }).kdePackages.kaccounts-providers.src
')
tar -xOf "$drive_provider_source" --wildcards '*/providers/google.provider.in' > "$drive_scratch/google.provider"
python3 -B scripts/google_drive_provider.py \
  --template "$drive_scratch/google.provider" \
  --client-json /absolute/private/path/to/downloaded-client.json \
  --output "$drive_scratch/provider-value.json"
sops set --value-file ../nix-secrets/secrets/secrets.yaml \
  '["accounts"]["google-drive"]["provider"]' "$drive_scratch/provider-value.json"
```

Replace only the downloaded-client path. Credentials are read from files, not
command arguments or shell history. After successful encryption, remove the
temporary files and directory. Keep the original download private.

After the encrypted secret exists, add this property inside the existing
`zeno` object in the private `vars/online-accounts.json`, alongside `accounts`:

```json
"googleDrive": { "enable": true }
```

Keep the existing account inventory intact. Publish the private secret and
account inventory first, then
update the public repository's `nix-secrets` lock pin and build Snowfall. An
enabled Drive provider requires this secret to exist before a full host build
can pass sops-nix validation. This change does not activate Snowfall.

## Connect accounts and open Drive

After activation and a new desktop login:

1. Open **System Settings → Online Accounts → Add New Account → Google Drive**.
   The private provider changes the Google entry's label to Google Drive.
1. Sign in and authorize the client you created. Repeat for each Google account
   whose Drive should appear in Dolphin. Enable its Google Drive service if
   KDE asks which services to use.
1. In Dolphin, enter `gdrive:/` in the location bar. Select an account and verify
   that its folders list correctly. Create, read and remove only a disposable
   test file when checking write access.

Existing KDE Google accounts created with KDE's shared client retain their old
tokens. Reauthorize those accounts through KDE if they lack Drive access; the
provider file does not grant existing tokens additional scopes automatically.
Removing/re-adding an account is a fallback in the KDE UI, not an automated
database migration. Thunderbird's managed accounts and tokens are independent.

KIO provides online file access through Dolphin and other KDE applications;
this is not an offline synchronization job or a FUSE mount for every program.
OneDrive and Proton Drive are outside this Google-specific integration.

## Validation

`checks.x86_64-linux.google-drive` evaluates KDE-wide package placement, user
secret wiring, disabled cases, XDG path selection, graphical startup dependencies
for both age and GPG keys, and coexistence with Thunderbird. It also builds the
SignOn runtime, checks plugin loading and activation paths, and runs the public
helper fixtures:

```bash
python3 -B -m unittest discover -s tests -p 'google_drive_provider_test.py'
nix build .#checks.x86_64-linux.google-drive
```

Source checks use dummy credentials only. Live acceptance also needs a
successful sign-in, a Drive listing in Dolphin and access after the short-lived
access token expires. Do not collect verbose authentication logs containing
tokens when reporting a failure.
