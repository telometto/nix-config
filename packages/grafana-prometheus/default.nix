{ lib, grafanaPlugins }:
let
  upstream = grafanaPlugins.prometheus;
in
# CVE-2026-106472: use the fixed standalone plugin until nixpkgs catches up.
if lib.versionAtLeast upstream.version "13.2.6" then
  upstream
else
  grafanaPlugins.grafanaPlugin {
    pname = "prometheus";
    inherit (lib.importTOML ./sources.toml) version packages;
    meta = {
      inherit (upstream.meta) description license maintainers;
    };
  }
