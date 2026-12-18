# User-specific configuration for zeno on avalanche host
# This file is automatically imported only for zeno on avalanche
{ pkgs, ... }:
{
  imports = [ ./zeno-desktop-ssh.nix ];

  home.packages = with pkgs; [
    # tuxguitar # Guitar tablature editor and player
    # pgadmin4-desktopmode # PostgreSQL administration tool; TODO: temporarily disabled due to build issues
    vorta # Borg backup GUI
    # logseq # issues with electron version
    rendercv
    claude-code
    signal-desktop
    uv
    # rustdesk-flutter
    # (jellyfin-media-player.override {
    #   qtwebengine = kdePackages.qtwebengine; # overridden due to CVEs
    # }) # disabled due to version mismatch; kept as reference
  ];

  hm = {
    programs = {
      development = {
        extraPackages = with pkgs; [
          vscode
          # jetbrains.idea-oss # disabled due to vulnerable package
        ];

        git.lfs = true;
      };
    };
  };
}
