# KDE SignOn runtime

The locked Qt6 `signond` lacks the OAuth2 authentication plugin and sign-in UI
used by KAccounts. This package builds the pinned Qt6 OAuth2 plugin and SignOn
UI alongside that daemon. It retains the daemon's built-in plugins and wraps
both `signond` and `signonpluginprocess` with the combined `SSO_PLUGINS_DIR`.
The daemon wrapper also supplies the executable search path used for its
plugin subprocesses. The UI uses the same Qt6 package set and its normal Qt
application wrapper.

The generated D-Bus service invokes the wrapped daemon. The KDE module gives
this package higher priority than a competing unwrapped package, so the system
profile selects the wrapped activation service. The UI activation service
invokes its packaged executable directly instead of the upstream Ubuntu
fallback command.

Sources and hashes are fixed in `default.nix`. The plugin uses the same author's
Qt6 port as the locked daemon; the UI revision contains its Qt6 port. When
changing any component or Qt package set, rerun the public `google-drive` check.
It constructs a profile with both daemon packages, verifies the selected service
and UI paths, and loads the real plugins to check `oauth2`/`web_server` and
`password`. Probe storage uses temporary XDG directories and a nonexistent
session bus. No daemon, account or authentication request is started.

Upstream: [OAuth2 plugin](https://gitlab.com/accounts-sso/signon-plugin-oauth2),
[SignOn UI](https://gitlab.com/accounts-sso/signon-ui),
[SignOn daemon](https://gitlab.com/accounts-sso/signond).
See the [Drive guide](../../docs/how-to-google-drive.md) for provider setup and
the separate live sign-in, Drive access and token-renewal acceptance checks.
