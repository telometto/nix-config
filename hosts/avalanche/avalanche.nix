{
  config,
  lib,
  pkgs,
  VARS,
  inputs,
  consts,
  ...
}:
let
  grafanaDashboards = import ../../lib/grafana-dashboards.nix { inherit lib pkgs; };
in
{
  programs.gamescope.enable = lib.mkForce false; # Issues on master with bubblewrap
  imports = [
    inputs.nixos-hardware.nixosModules.lenovo-thinkpad-p51
  ];

  networking = {
    hostName = lib.mkForce "avalanche";
    hostId = lib.mkForce "31a76aff";

    firewall = rec {
      enable = true;

      allowedTCPPorts = [ ];
      allowedUDPPorts = allowedTCPPorts;

      allowedTCPPortRanges = [ ];
      allowedUDPPortRanges = allowedTCPPortRanges;
    };
  };

  sys = {
    role.desktop.enable = true;

    # Bootstrap the fresh Disko installation with systemd-boot.  The desktop
    # role enables Lanzaboote, but the new /var/lib/sbctl key bundle does not
    # exist after the disk is wiped.  After the first successful boot, create
    # fresh keys, remove this override, and rebuild to enable Lanzaboote again.
    boot.lanzaboote.enable = lib.mkForce false;

    desktop.flavor = "gnome";

    users = {
      zeno.enable = true;
      frankie.enable = true;
    };

    nix.distributedBuilds = {
      enable = true;

      buildMachines = [
        {
          hostName = "snowfall";
          systems = [ "x86_64-linux" ];
          sshUser = "zeno";
          sshKey = "/home/zeno/.ssh/nix-build-avalanche";
          maxJobs = 16;
          speedFactor = 3;
          supportedFeatures = [
            "kvm"
            "big-parallel"
            "benchmark"
          ];
        }
      ];
    };

    programs = {
      nix-ld.enable = true;
      python-venv.enable = true;
    };

    ## Pull specific packages from different nixpkgs inputs
    # overlays = {
    #   fromInputs = {
    #     nixpkgs-small = [
    #       "pipx"
    #       "openrazer"
    #     ];
    #     nixpkgs-unstable = [ "vscode" ];
    #   };

    #   ## Add custom overlays
    #   custom = [
    #     (final: prev: {
    #       openldap = prev.openldap.overrideAttrs {
    #         doCheck = !prev.stdenv.hostPlatform.isi686; # temporary fix for 513245
    #       };

    #       pipx = prev.pipx.overrideAttrs {
    #         # Issues on master
    #         doInstallCheck = false;
    #       };
    #     })
    #   ];
    # };

    services = {
      vscode-server.enable = true;

      resolved = {
        enableDNS = false;
        enableFallbackDNS = true;

        enableLLMNR = true;
        LLMNR = "resolve";
      };

      tailscale = {
        interface = "wlp4s0";
        openFirewall = true;
      };

      cloudflareAccessIpUpdater = {
        enable = true;
        accountIdFile = config.sys.secrets.cloudflareAccountIdFile;
        policyIdFile = config.sys.secrets.cloudflarePolicyIdFile;
        apiTokenFile = config.sys.secrets.cloudflareAccessApiTokenFile;
        interval = "30min";
      };

      # Enable RAPL power monitoring for CPU
      prometheusExporters.node = {
        enable = false;
        enableRapl = true;
        port = consts.ports.host.nodeExporter;
      };

      prometheus = {
        # Avalanche no longer collects local metrics; keep the stack disabled
        # to avoid its services contributing to shutdown latency.
        enable = false;
        port = consts.ports.host.prometheus;
        listenAddress = "127.0.0.1";
        openFirewall = false;
        scrapeInterval = "15s";
      };

      grafana = {
        enable = false;
        port = consts.ports.host.grafana;
        addr = "127.0.0.1";
        openFirewall = false;

        provision.dashboards = {
          # Community dashboards (automatically fetched from grafana.com)
          "node-exporter-full" = grafanaDashboards.community.node-exporter-full;
        };
      };

      # Avalanche no longer collects local metrics; do not send remote writes.
      victoriametricsRemoteWrite = {
        enable = false;
        vmHost = "blizzard"; # Tailscale hostname
        vmPort = consts.ports.host.victoriametrics;
      };

      # nfs = {
      #   enable = true;
      #   server = {
      #     enable = true;
      #     exports = ''
      #       /run/media/zeno/personal/nfs-oldie 192.168.2.0/24(rw,sync,nohide,no_subtree_check)
      #     '';
      #     openFirewall = false;
      #   };
      # };
    };

    # storage = {
    #   filesystems = {
    #     enable = true;

    #     mounts = {
    #       personal = {
    #         device = "76177a35-e3a1-489f-9b21-88a38a0c1d3e";
    #         mountPoint = "personal";
    #         options = [ "defaults" ]; # Primary drive - no nofail
    #       };

    #       samsung = {
    #         device = "e7e653c3-361c-4fb2-a65e-13fdcb1e6e25";
    #         mountPoint = "samsung";
    #         options = [ "defaults" "nofail" ]; # Secondary drive - with nofail
    #       };
    #     };

    #     # autoScrub.enable = true by default
    #     # autoScrub.interval = "weekly" by default
    #   };
    # };
  };

  fileSystems = {
    "/mnt/backups" = {
      device = "${consts.tailscale.hosts.blizzard.ipv4}:/rpool/enc/transfers";
      fsType = "nfs";
      options = [
        "nofail"
        "x-systemd.automount"
        "x-systemd.idle-timeout=600"
      ];
    };
  };

  boot.extraModprobeConfig = ''
    # Keep Bluetooth coexistence disabled for better BT audio stability
    options iwlwifi bt_coex_active=0

    # Enable software crypto (helps BT coexistence sometimes)
    options iwlwifi swcrypto=1

    # Disable power saving on Wi-Fi module to reduce radio state changes that might disrupt BT
    options iwlwifi power_save=0

    # Disable Unscheduled Automatic Power Save Delivery (U-APSD) to improve BT audio stability
    options iwlwifi uapsd_disable=1

    # Disable D0i3 power state to avoid problematic power transitions
    options iwlwifi d0i3_disable=1

    # Set power scheme for performance (iwlmvm)
    options iwlmvm power_scheme=1
  '';

  hardware = {
    cpu.intel.updateMicrocode = lib.mkDefault true;

    bluetooth = {
      enable = true;

      powerOnBoot = true;
      settings = {
        General = {
          ControllerMode = "bredr"; # Fix frequent Bluetooth audio dropouts
          Experimental = true;
          FastConnectable = true;
        };

        Policy.AutoEnable = false;
      };
    };
  };

  programs.virt-manager.enable = true;

  services.rpcbind.enable = lib.mkDefault true;

  system.stateVersion = "26.05";
}
