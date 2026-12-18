# User-specific configuration for gianluca on kaizer host
# This file is automatically imported only for gianluca user on kaizer
{ config, ... }:
let
  inherit (config.lib.file) mkOutOfStoreSymlink;
  userApplications = "${config.home.profileDirectory}/share/applications";
in
{
  # Follow the active profiles instead of the store paths captured by KDE.
  home.file = {
    "Desktop/brave-origin.desktop".source =
      mkOutOfStoreSymlink "${userApplications}/brave-origin.desktop";

    "Desktop/steam.desktop".source =
      mkOutOfStoreSymlink "/run/current-system/sw/share/applications/steam.desktop";

    "Desktop/vesktop.desktop".source = mkOutOfStoreSymlink "${userApplications}/vesktop.desktop";
  };
}
