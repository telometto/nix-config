# RustDesk unattended Wayland packaging

Kaizer and Snowfall use `rustdesk-flutter` from the `nixpkgs-rustdesk` input.
The branch name `add-rustdesk-nightly` is historical. The
[consolidated package](https://github.com/telometto/nixpkgs/blob/68385355d55c07977e81400c9d237bd949313cdf/pkgs/by-name/ru/rustdesk-flutter/package.nix)
builds stable RustDesk 1.5.5 with `drm` and `drm-wake`, loads libdrmtap 0.6.1
from the Nix store, and restores the wrapper environment for session
processes. It also recognizes the Plasma Login Wayland greeter alongside
SDDM and GDM.

[The shared service](../modules/services/rustdesk-unattended.nix) opts into
DRM capture, runs as root and provides `uinput` and `sudo`. Kaizer appends its
managed settings patch to the package's existing patches. Snowfall uses the
package unchanged.

## Retiring the fork

Track [Nixpkgs PR #561724](https://github.com/NixOS/nixpkgs/pull/561724).
Wait until the primary channel's locked revision includes the DRM features,
library, wrapper and greeter support. A matching RustDesk version alone
does not establish this.

1. Move both hosts and the RustDesk checks to the primary package set.
   Preserve Kaizer's managed settings patch and the greeter tests. If the
   new package moves or replaces the fixture, update `rustdesk-config` to
   retain both filtered and preserved service environment cases.
1. Remove the separate input and its lock entry together with that change.
1. Run `rustdesk-config` and `rustdesk-greeter` and build both clients.
1. Keep independent SSH or console access. On [both hosts](rustdesk.md#both-hosts),
   verify video, keyboard and pointer input after logout **before a restart**,
   after restarting the service at the greeter and after login. Check the
   runtime file, credential and Blizzard connection on
   [Kaizer only](rustdesk.md#kaizer-only).
