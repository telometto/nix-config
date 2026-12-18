{
  lib,
  config,
  pkgs,
  ...
}:
let
  cfg = config.hm.desktop.kde;
  sshAskpass = "${pkgs.kdePackages.ksshaskpass}/bin/ksshaskpass";
  nomacsDesktop = [ "org.nomacs.ImageLounge.desktop" ];

  sshAddKeysScript = pkgs.writeShellScript "ssh-add-keys" ''
    set -eu

    if [ -z "''${SSH_AUTH_SOCK:-}" ]; then
      if [ -z "''${XDG_RUNTIME_DIR:-}" ]; then
        echo "XDG_RUNTIME_DIR is not set; cannot locate SSH agent socket" >&2
        exit 1
      fi
      export SSH_AUTH_SOCK="$XDG_RUNTIME_DIR/ssh-agent"
    fi

    timeout=${toString cfg.sshAgentTimeout}
    while [ ! -S "$SSH_AUTH_SOCK" ]; do
      if [ $timeout -le 0 ]; then
        echo "SSH agent socket did not become available in time" >&2
        exit 1
      fi
      sleep 1
      timeout=$((timeout - 1))
    done

    timeout=${toString cfg.kwalletTimeout}
    while ! ${pkgs.kdePackages.kwallet}/bin/kwallet-query -l ${lib.escapeShellArg cfg.kwalletName} > /dev/null 2>&1; do
      if [ $timeout -le 0 ]; then
        echo "KWallet not available yet, skipping automatic SSH key import"
        echo "Keys can be added manually with: ssh-add"
        exit 0
      fi
      sleep 1
      timeout=$((timeout - 1))
    done

    if [ -z "''${HOME:-}" ]; then
      export HOME=${lib.escapeShellArg config.home.homeDirectory}
      echo "HOME is not set; falling back to configured home directory: $HOME" >&2
    fi

    currentUid="$(${pkgs.coreutils}/bin/id -u)"
    sshDir="$HOME/.ssh"
    [ -d "$sshDir" ] || exit 0

    if ! realSshDir="$(${pkgs.coreutils}/bin/readlink -f "$sshDir" 2>/dev/null)"; then
      echo "Skipping SSH key import because $sshDir could not be resolved" >&2
      exit 0
    fi

    sshDirUid="$(${pkgs.coreutils}/bin/stat -c %u "$realSshDir" 2>/dev/null || true)"
    if [ "$sshDirUid" != "$currentUid" ]; then
      echo "Skipping SSH key import because $realSshDir is not owned by the current user" >&2
      exit 0
    fi

    # Auto-discover SSH keys from this session user's ~/.ssh only:
    # for every .pub file, import the private counterpart.
    for pubKey in "$sshDir"/*.pub; do
      [ -e "$pubKey" ] || continue
      keyName="$(${pkgs.coreutils}/bin/basename "$pubKey" .pub)"
      privKey="$sshDir/$keyName"
      ${lib.optionalString (cfg.excludeKeys != [ ]) ''
        skip=0
        for excl in ${lib.escapeShellArgs cfg.excludeKeys}; do
          [ "$keyName" = "$excl" ] && skip=1 && break
        done
        [ "$skip" = "1" ] && continue
      ''}
      [ -f "$privKey" ] || continue

      if ! realPrivKey="$(${pkgs.coreutils}/bin/readlink -f "$privKey" 2>/dev/null)"; then
        echo "Skipping key that could not be resolved: $privKey"
        continue
      fi

      case "$realPrivKey" in
        "$realSshDir"/*) ;;
        *)
          echo "Skipping key outside this user's ~/.ssh: $privKey"
          continue
          ;;
      esac

      keyUid="$(${pkgs.coreutils}/bin/stat -c %u "$realPrivKey" 2>/dev/null || true)"
      if [ "$keyUid" != "$currentUid" ]; then
        echo "Skipping key not owned by the current user: $privKey"
        continue
      fi

      if ${pkgs.openssh}/bin/ssh-keygen -l -f "$privKey" > /dev/null 2>&1; then
        echo "Adding key: $privKey"
        ${pkgs.openssh}/bin/ssh-add "$privKey" </dev/null || true
      else
        echo "Skipping invalid key: $privKey"
      fi
    done
  '';
in
{
  imports = [
    (lib.mkRemovedOptionModule [ "hm" "desktop" "kde" "extraConfig" ] ''
      Set native Home Manager options directly in a role, host, or user override instead.
      This option never applied its settings.
    '')
  ];

  options.hm.desktop.kde = {
    enable = lib.mkEnableOption "KDE Plasma desktop environment configuration";

    yakuake.enable = lib.mkEnableOption "Yakuake terminal" // {
      default = true;
    };

    extraPackages = lib.mkOption {
      type = lib.types.listOf lib.types.package;
      default = [ ];
      description = "Additional KDE packages to install";
    };

    excludeKeys = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "SSH key filenames in ~/.ssh to skip during auto-import (base name without .pub extension).";
      example = [
        "id_ed25519"
        "work_rsa"
      ];
    };

    kwalletName = lib.mkOption {
      type = lib.types.str;
      default = "kdewallet";
      description = ''
        Name of the KWallet to use for SSH key storage.
        Typical values are "kdewallet" (the default wallet), "default", or a custom wallet name.
        Example: "kdewallet"
      '';
    };

    sshAgentTimeout = lib.mkOption {
      type = lib.types.ints.positive;
      default = 30;
      description = "Seconds to wait for the SSH agent socket before failing.";
    };

    kwalletTimeout = lib.mkOption {
      type = lib.types.ints.positive;
      default = 30;
      description = "Seconds to wait for KWallet before skipping automatic SSH key import.";
    };
  };

  config = lib.mkIf cfg.enable {
    home.packages =
      with pkgs;
      [ nomacs ]
      ++ (with kdePackages; [
        kate
        kdeconnect-kde
        kcalc
        kolourpaint
        plasma-vault
      ])
      ++ lib.optional cfg.yakuake.enable kdePackages.yakuake
      ++ cfg.extraPackages;

    xdg = {
      mimeApps = {
        enable = lib.mkDefault true;
        defaultApplicationPackages = with pkgs; [ nomacs ];
        defaultApplications = {
          "image/png" = nomacsDesktop;
          "image/jpeg" = nomacsDesktop;
          "image/jpg" = nomacsDesktop;
          "image/webp" = nomacsDesktop;
          "image/gif" = nomacsDesktop;
        };
      };
    };

    # Set environment variables for SSH agent and KWallet integration
    home.sessionVariables = {
      SSH_ASKPASS = sshAskpass;
      SSH_ASKPASS_REQUIRE = "prefer";
    };

    # Automatic SSH key import: auto-discovers private keys by .pub counterpart
    systemd.user.services."ssh-add-keys" = {
      Unit = {
        Description = "Load SSH keys into the agent using KWallet";

        After = [
          "graphical-session.target"
          "ssh-agent.service"
        ];

        Wants = [
          "ssh-agent.service"
        ];
      };

      Service = {
        Type = "oneshot";
        RemainAfterExit = false;

        Restart = "on-failure";
        RestartSec = "5s";

        Environment = [
          "SSH_ASKPASS=${sshAskpass}"
          "SSH_ASKPASS_REQUIRE=prefer"
        ];

        PassEnvironment = [
          "DISPLAY"
          "WAYLAND_DISPLAY"
          "DBUS_SESSION_BUS_ADDRESS"
          "XAUTHORITY"
          "SSH_AUTH_SOCK"
          "XDG_RUNTIME_DIR"
        ];

        ExecStart = sshAddKeysScript;
      };

      Install = {
        WantedBy = [ "graphical-session.target" ];
      };
    };
  };
}
