# Host-specific user overrides for kaizer
# These settings will be applied to all users on kaizer host
{ lib, pkgs, ... }:
{
  home.packages = with pkgs; [
    # RustDesk is installed system-wide by sys.services.rustdeskUnattended.
    polychromatic # Razer configuration tool
    # kdePackages.krdc
  ];

  programs.ghostty.enable = lib.mkForce false;

  systemd.user = {
    services.kaizer-flatpak-update-user = {
      Unit = {
        Description = "Update user Flatpak applications and runtimes";
      };

      Service = {
        Type = "oneshot";
        ExecStart = "${pkgs.flatpak}/bin/flatpak --user update -y --noninteractive";
      };
    };

    timers.kaizer-flatpak-update-user = {
      Unit = {
        Description = "Daily update of user Flatpak applications and runtimes";
      };

      Timer = {
        OnCalendar = "daily";
        Persistent = true;
        RandomizedDelaySec = "1h";
      };

      Install = {
        WantedBy = [ "timers.target" ];
      };
    };
  };

  hm = {
    desktop.kde.yakuake.enable = false;

    programs = {
      media = {
        enable = true;

        mpv.enable = true;
        yt-dlp.enable = true;
        protonmail-desktop.enable = false;
      };

      gaming = {
        bbe.enable = false;
        lutris.enable = lib.mkForce false;
      };
    };
  };
}
