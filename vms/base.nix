{
  lib,
  pkgs,
  VARS,
  inputs,
  ...
}:
{
  imports = [
    inputs.nix-microvms.nixosModules.default
    ../modules/security/secrets.nix
    ../modules/services/arr-exporter.nix
    ../modules/services/nfs.nix
    ../modules/services/traefik.nix
  ];

  microvmServices = {
    # The registry adapter already supplies the store share and /persist image.
    shareStore.enable = false;
    admin = {
      enable = true;
      authorizedKeys = [ VARS.users.zeno.sshPubKey ];
    };
    volumes.ssh.enable = false;
  };

  # Minimal security-focused baseline for service VMs
  # Import this module for any MicroVM that should have a minimal attack surface.
  # Note: this module intentionally uses the standard kernel packages for
  # compatibility; it does not provide the hardened kernel variant by default.
  boot = {
    kernelPackages = lib.mkDefault pkgs.linuxPackages;

    kernelParams = [
      "quiet"
      "mitigations=auto"
    ];

    kernel.sysctl = {
      # Common reverse-path, redirect and kernel-access defaults come from
      # the library. Trigger retains its local loose-filtering override.
      # Ignore ICMP broadcast requests to prevent Smurf attacks
      "net.ipv4.icmp_echo_ignore_broadcasts" = 1;

      # Disable source routing to prevent packet routing manipulation
      "net.ipv4.conf.all.accept_source_route" = 0;
      "net.ipv4.conf.default.accept_source_route" = 0;

      # Disable ICMP redirects to prevent routing table manipulation
      "net.ipv4.conf.all.send_redirects" = 0;
      "net.ipv4.conf.default.send_redirects" = 0;

      # Disable core dumps to prevent sensitive data leaks
      "kernel.core_pattern" = "|/bin/false";
    };

    blacklistedKernelModules = [
      "bluetooth"
      "btusb"
      "uvcvideo"
    ];
  };

  services = {
    udisks2.enable = false;

    journald.settings.Journal = {
      SystemMaxUse = "100M";
      RuntimeMaxUse = "50M";
    };

    openssh = {
      enable = true;

      hostKeys = [
        {
          path = "/persist/ssh/ssh_host_ed25519_key";
          type = "ed25519";
        }
        {
          path = "/persist/ssh/ssh_host_rsa_key";
          type = "rsa";
          bits = 4096;
        }
      ];

      settings = {
        X11Forwarding = false;
        AllowAgentForwarding = false;
        AllowTcpForwarding = false;
        MaxAuthTries = 3;
        ClientAliveInterval = 300;
        ClientAliveCountMax = 2;
      };
    };
  };

  security = {
    apparmor = {
      enable = lib.mkDefault true;
      enableCache = false;
      killUnconfinedConfinables = lib.mkDefault true;

      packages = [
        pkgs.apparmor-profiles
      ];
    };

    pam.loginLimits = [
      {
        domain = "*";
        type = "hard";
        item = "core";
        value = "0";
      }
    ];
  };

  networking.firewall = {
    allowPing = lib.mkDefault false;
    logRefusedConnections = false;
  };

  i18n.defaultLocale = lib.mkDefault "en_US.UTF-8";

  nix.settings = {
    auto-optimise-store = true;
    experimental-features = [
      "nix-command"
      "flakes"
    ];
  };

  environment = {
    etc."profile.local".text = ''
      umask 027
    '';

    systemPackages = with pkgs; [
      vim
      htop
      curl
      jq
    ];
  };

  users.mutableUsers = false;
  systemd.tmpfiles.rules = [ "d /persist/ssh 0700 root root -" ];

  system.stateVersion = "24.11";
}
