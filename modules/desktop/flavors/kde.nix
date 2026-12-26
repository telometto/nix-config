{
  lib,
  config,
  pkgs,
  ...
}:
let
  inherit (config.services) displayManager;
  greeterConfig = "${config.users.users.plasmalogin.home}/.config";
  inputDefaults = pkgs.writeText "kcminputrc" ''
    [Keyboard]
    NumLock=0
  '';
  signonRuntime = pkgs.callPackage ../../../packages/kde-signon { };
in
{
  config = lib.mkIf (config.sys.desktop.flavor == "kde") {
    assertions = [
      {
        assertion = !(displayManager.plasma-login-manager.enable && displayManager.sddm.enable);
        message = "Select only one of Plasma Login Manager and SDDM.";
      }
    ];

    # KWin reads Num Lock from the greeter account. Seed only missing settings
    # so Plasma's login screen settings can still sync a custom kcminputrc.
    systemd.tmpfiles.rules = lib.mkIf displayManager.plasma-login-manager.enable [
      "d ${greeterConfig} 0755 plasmalogin plasmalogin - -"
      "C ${greeterConfig}/kcminputrc 0644 plasmalogin plasmalogin - ${inputDefaults}"
    ];

    services = {
      xserver.enable = lib.mkDefault false;
      desktopManager.plasma6.enable = lib.mkDefault true;

      displayManager = {
        plasma-login-manager.enable = lib.mkDefault (!displayManager.sddm.enable);
        sddm.autoNumlock = lib.mkDefault true;
      };
    };

    environment = {
      variables.SSH_ASKPASS_REQUIRE = lib.mkDefault "prefer";

      systemPackages =
        (with pkgs.kdePackages; [
          qtwebengine
          flatpak-kcm
          kaccounts-integration
          kaccounts-providers
          kio-gdrive
        ])
        ++ [
          # Prefer the wrapped D-Bus runtime over an unwrapped signond package.
          (lib.hiPrio signonRuntime)
        ];

      plasma6.excludePackages = with pkgs.kdePackages; [
        elisa
        gwenview
        khelpcenter
      ];
    };

    programs = {
      kdeconnect.enable = lib.mkDefault true;

      xwayland.enable = lib.mkDefault true;

      # Configure SSH agent to work with KDE/KWallet
      ssh = {
        startAgent = lib.mkDefault true;
        enableAskPassword = lib.mkDefault true;
        askPassword = lib.mkDefault "${pkgs.kdePackages.ksshaskpass}/bin/ksshaskpass";
      };
    };

    # Prefer KDE portal
    # xdg.portal = {
    #   enable = lib.mkDefault true;
    #   extraPortals = with pkgs; lib.mkForce [ xdg-desktop-portal-kde ];
    #   xdgOpenUsePortal = lib.mkDefault true;
    #   config.common.default = lib.mkDefault "*";
    # };

    security.pam.services = {
      login = {
        enableAppArmor = true;
        gnupg.enable = true;
      };
    };
  };
}
