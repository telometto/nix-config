{
  config,
  lib,
  VARS,
  pkgs,
  consts,
  inputs,
  ...
}:
let
  grafanaDashboards = import ../../lib/grafana-dashboards.nix { inherit lib pkgs; };
  grafanaDomain = "metrics2.${VARS.domains.public}";
  blizzardIp = consts.tailscale.hosts.blizzard.ipv4;
in
{
  imports = [
    inputs.chaotic.nixosModules.nyx-cache
    inputs.chaotic.nixosModules.nyx-overlay
  ];

  programs.gamescope.enable = lib.mkForce false; # Issues on master with bubblewrap
  networking = {
    hostName = lib.mkForce "snowfall";
    hostId = lib.mkForce "131b6b39";

    firewall = rec {
      enable = true;

      allowedTCPPorts = [ ];
      allowedUDPPorts = allowedTCPPorts;

      allowedTCPPortRanges = [ ];
      allowedUDPPortRanges = allowedTCPPortRanges;
    };
  };

  boot.kernelPackages = pkgs.linuxPackages_cachyos;

  sys = {
    role.desktop.enable = true;

    security.sandflyTarget = {
      enable = true;
      tailscalePolicyReady = true;
      listenAddress = consts.tailscale.hosts.snowfall.ipv4;
      authorizedKeys = [
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMZyLM+KB77uiVvCwMNetNam1Qmf4jxcD7IP9z2hJ7qd sandfly-generated-key-20261005142820"
      ];
    };

    desktop.flavor = "kde";

    users = {
      zeno.enable = true;
      frankie.enable = false;
    };

    nix.distributedBuilds = {
      enable = false;

      # Expose Snowfall as a remote builder using the non-root zeno account.
      server = {
        enable = true;
        write = true;
        keys = [
          "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEQTcAYsH7h3NCcqoeivDFUQeVbxgLKwuyXL9zhgOYs6 nix-build-snowfall"
          "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIK7+oDYCwh1WRnSNBb9W3L1mJ6ym4IfoJhKu9+EFnIuf nix-build-blizzard"
          "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOkJDRVwne3l+YumnbTO9DSVnmaf0dmVEKbajEY6lDiA nix-build-avalanche"
          "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFwGM9ubmw5XIOeE9U0sp2p4co/xHDpbXcMIxrewL1js nix-build-kaizer"
        ];
      };

      buildMachines = [
        {
          hostName = "blizzard";
          systems = [ "x86_64-linux" ];
          sshUser = "zeno";
          sshKey = "/home/zeno/.ssh/id_ed25519";
          maxJobs = 8;
          speedFactor = 2;
          supportedFeatures = [
            "kvm"
            "big-parallel"
          ];
        }
      ];
    };

    virtualisation.libvirtd.enable = true;

    programs = {
      nix-ld.enable = true;
      python-venv.enable = true;
    };

    ## Pull specific packages from different nixpkgs inputs
    overlays = {
      fromInputs = {
        # nixpkgs-gnupg = [ "gnupg" ];

        # nixpkgs = [
        #   "pipx"
        #   "openrazer"
        # ];

        # nixpkgs-beta = [ "pipx" ];

        nixpkgs-unstable = [
          "vscode"
          "codex"
          "chatgpt"
          "ladybird"
        ];

        # Remove once the locked nixpkgs includes the JPEG XL orientation fix
        # from https://github.com/NixOS/nixpkgs/pull/605339 and mat2 builds.
        nixpkgs-unstable-small = [ "mat2" ];

        # nixpkgs-stable-small = [ "openblas" ];
      };
    };

    services = {
      vscode-server.enable = true;

      resolved = {
        enableDNS = false;
        enableFallbackDNS = true;

        enableLLMNR = true;
        LLMNR = "resolve";
      };

      tailscale = {
        interface = "enp5s0";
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
        enableRapl = true;
        port = consts.ports.host.nodeExporter;
      };

      # Norwegian electricity price exporter (NO2 = Sør-Norge)
      electricityPriceExporter = {
        enable = true;
        port = consts.ports.host.electricityPriceExporter;
        priceArea = "NO2";
      };

      /*
        nfs = {
          enable = true;

          server = {
            enable = true;
            exports = ''
              /run/media/zeno/personal/nfs-oldie 192.168.2.0/24(rw,sync,nohide,no_subtree_check)
            '';
            openFirewall = false;
          };
        };
      */

      prometheus = {
        enable = lib.mkDefault true;
        port = consts.ports.host.prometheus;
        listenAddress = "127.0.0.1";
        openFirewall = lib.mkDefault false;
        scrapeInterval = "15s";

        extraScrapeConfigs = [
          {
            job_name = "traefik";
            static_configs = [
              {
                targets = [ "localhost:8080" ];
              }
            ];
          }
          {
            job_name = "electricity-price";
            static_configs = [
              {
                targets = [ "localhost:${toString config.sys.services.electricityPriceExporter.port}" ];
              }
            ];
            scrape_interval = "5m"; # Prices change hourly, no need to scrape often
          }
        ];
      };

      grafana = {
        enable = lib.mkDefault true;
        port = consts.ports.host.grafana;

        addr = "127.0.0.1";
        openFirewall = lib.mkDefault false;
        domain = grafanaDomain;

        provision.dashboards = {
          # Community dashboards (automatically fetched from grafana.com)
          "node-exporter-full" = grafanaDashboards.community.node-exporter-full;
          # Custom dashboards
          "power-consumption" = grafanaDashboards.custom.power-consumption;
        };

        reverseProxy = {
          enable = true;
          domain = grafanaDomain;
          cfTunnel.enable = true;
        };
      };

      cloudflared = {
        enable = true;
        tunnelId = "8e2c0187-8e1c-4700-958f-a8276707e641";
        credentialsFile = config.sys.secrets.cloudflaredCredentialsFile;

        ingress = {
          ${grafanaDomain} = "http://localhost:${toString config.sys.services.grafana.port}";
        };
      };

      grafanaCloud = {
        enable = false;

        username = "2710025";
        remoteWriteUrl = "https://prometheus-prod-39-prod-eu-north-0.grafana.net/api/prom/push";
      };

      # Remote write metrics to central VictoriaMetrics on Blizzard for long-term storage
      victoriametricsRemoteWrite = {
        enable = true;
        vmHost = "blizzard"; # Tailscale hostname
        vmPort = consts.ports.host.victoriametrics;
        basicAuth = {
          username = consts.victoriametrics.username;
          passwordFile = config.sops.secrets."victoriametrics/remote_write_password".path;
        };
      };

      traefik = {
        enable = true;
        accessLog = true;
        metrics = true;

        dashboard = {
          enable = true;
          domain = "${config.networking.hostName}.${consts.tailscale.suffix}";
        };

        certResolvers.myresolver.tailscale = { };
      };
    };

    storage = {
      filesystems = {
        enable = true;

        mounts = {
          personal = {
            device = "76177a35-e3a1-489f-9b21-88a38a0c1d3e";
            mountPoint = "personal";
            options = [ "defaults" ];
          };

          samsung = {
            device = "e7e653c3-361c-4fb2-a65e-13fdcb1e6e25";
            mountPoint = "samsung";
            options = [
              "defaults"
              "nofail"
            ];
          };
        };
      };
    };
  };

  services = {
    stirling-pdf = {
      enable = false;
      environment.SERVER_PORT = 50000;
    };

    rpcbind.enable = lib.mkDefault true;
  };

  fileSystems = {
    "/mnt/backups" = {
      device = "${blizzardIp}:/rpool/enc/transfers";
      fsType = "nfs";
      options = [
        "nofail"
        "x-systemd.automount"
        "x-systemd.idle-timeout=600"
      ];
    };

    "/mnt/media" = {
      device = "${blizzardIp}:/rpool/unenc/media/data/media";
      fsType = "nfs";
      options = [
        "nofail"
        "x-systemd.automount"
        "x-systemd.idle-timeout=600"
      ];
    };
  };

  hardware = {
    cpu.amd.updateMicrocode = lib.mkDefault true;

    bluetooth = {
      enable = true;
      powerOnBoot = true;
    };

    openrazer = {
      enable = lib.mkDefault true;
      users = [ VARS.users.zeno.user ];
    };

    amdgpu.initrd.enable = lib.mkDefault true;

    graphics = {
      enable = lib.mkDefault true;
      enable32Bit = lib.mkDefault true;
    };
  };

  system.stateVersion = "24.05";
}
