{
  description = "NixOS configuration with auto-imported modules";

  inputs = {
    # RustDesk nightly until the package is merged into nixpkgs.
    nixpkgs-rustdesk.url = "github:telometto/nixpkgs/add-rustdesk-nightly";

    # Primary channel - most packages come from here
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";
    deploy-rs = {
      url = "github:serokell/deploy-rs/34e1c5895f8bfd00e2dfb12548c0041407dce717";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Bleeding edge
    nixpkgs-master.url = "github:NixOS/nixpkgs/master";
    # Latest stable alias (same target as nixpkgs; kept for symmetry and future bumps)
    nixpkgs-beta.url = "github:NixOS/nixpkgs/27.05-pre";
    nixpkgs-stable-small.url = "github:NixOS/nixpkgs/nixos-26.11-small";
    # Unstable forward-pin: use sys.overlays.fromInputs for packages that need nixos-unstable
    nixpkgs-unstable.url = "github:NixOS/nixpkgs/nixos-unstable";
    # Bleeding-edge forward-pin: use sys.overlays.fromInputs to pull individual packages from here
    nixpkgs-unstable-small.url = "github:NixOS/nixpkgs/nixos-unstable-small";

    nixos-hardware.url = "github:NixOS/nixos-hardware/master";

    # Keep Nyx's own dependency pins to match its precompiled kernels and modules.
    chaotic.url = "github:chaotic-cx/nyx/nyxpkgs-unstable";

    flake-compat = {
      url = "github:NixOS/flake-compat";
      flake = false;
    };

    gitignore = {
      url = "github:hercules-ci/gitignore.nix";
      flake = false;
    };

    nur = {
      url = "github:nix-community/NUR";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    hm-stable = {
      url = "github:nix-community/home-manager/release-26.11";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    autotidy = {
      url = "github:prettymuchbryce/autotidy";
      inputs = {
        nixpkgs.follows = "nixpkgs";
        home-manager.follows = "hm-stable";
      };
    };

    lanzaboote = {
      url = "github:nix-community/lanzaboote/v1.2.0";
      inputs = {
        nixpkgs.follows = "nixpkgs";
        pre-commit.inputs.flake-compat.follows = "flake-compat";
      };
    };

    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    nix-secrets = {
      url = "git+ssh://git@github.com/telometto/nix-secrets.git";
      flake = true;
    };

    microvm = {
      url = "github:microvm-nix/microvm.nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    nix-microvms = {
      url = "github:telometto/nix-microvms";
      inputs = {
        nixpkgs.follows = "nixpkgs";
        microvm.follows = "microvm";
        treefmt-nix.follows = "treefmt-nix";
      };
    };

    disko = {
      url = "github:nix-community/disko/latest";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    hyprland = {
      url = "github:hyprwm/Hyprland";
      inputs = {
        pre-commit-hooks.inputs.flake-compat.follows = "flake-compat";
      };
    };

    nix-colors.url = "github:misterio77/nix-colors";

    quadlet-nix.url = "github:SEIAROTg/quadlet-nix";

    treefmt-nix = {
      url = "github:numtide/treefmt-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    vscode-server.url = "github:nix-community/nixos-vscode-server";
  };

  outputs =
    inputs@{
      self,
      nixpkgs,
      nix-secrets,
      ...
    }:
    let
      system = "x86_64-linux";
      VARS = import nix-secrets.vars.varsFile;
      consts = import ./lib/constants.nix;
      deployChecks = inputs.deploy-rs.lib.${system}.deployChecks self.deploy;
      treefmtEval = inputs.treefmt-nix.lib.evalModule nixpkgs.legacyPackages.${system} ./treefmt.nix;
      microvmConfigurations = import ./vms/flake-microvms.nix {
        inherit
          inputs
          system
          VARS
          consts
          ;
      };
      mkHost =
        hostname: extraModules:
        nixpkgs.lib.nixosSystem {
          inherit system;
          modules = [
            ./system-loader.nix
            ./host-loader.nix
            inputs.disko.nixosModules.disko
            inputs.hm-stable.nixosModules.home-manager
            inputs.sops-nix.nixosModules.sops
            inputs.lanzaboote.nixosModules.lanzaboote
            inputs.microvm.nixosModules.host
            inputs.quadlet-nix.nixosModules.quadlet
          ]
          ++ extraModules;
          specialArgs = {
            inherit
              inputs
              system
              VARS
              consts
              self
              hostname
              ;
            jellyfinSettings = import ./vms/jellyfin-settings.nix;
          };
        };
    in
    {
      nixosConfigurations = import ./lib/host-configurations.nix {
        physicalHosts = builtins.fromJSON (builtins.readFile ./lib/physical-hosts.json);
        inherit mkHost microvmConfigurations;
      };

      formatter.${system} = treefmtEval.config.build.wrapper;
      deploy.nodes.blizzard = import ./lib/blizzard-deployment.nix {
        deployLib = inputs.deploy-rs.lib.${system};
        configuration = self.nixosConfigurations.blizzard;
        hostname = consts.tailscale.hosts.blizzard.ipv4;
        sshUser = VARS.users.zeno.user;
      };
      apps.${system}.deploy = {
        type = "app";
        program = "${inputs.deploy-rs.packages.${system}.deploy-rs}/bin/deploy";
      };
      packages.${system} = {
        deploy-rs = inputs.deploy-rs.packages.${system}.deploy-rs;
        security-log-archive =
          nixpkgs.legacyPackages.${system}.callPackage ./packages/security-log-archive
            { };
        deployment-record = nixpkgs.legacyPackages.${system}.callPackage ./packages/deployment-record { };
      };
      checks.${system} = {
        inherit (deployChecks) deploy-schema deploy-activate;
        controlled-deployment = import ./tests/controlled-deployment.nix {
          pkgs = nixpkgs.legacyPackages.${system};
          deployInput = inputs.deploy-rs;
        };
        deployment-provenance = import ./tests/deployment-provenance.nix {
          pkgs = nixpkgs.legacyPackages.${system};
        };
        architecture-inventory = import ./tests/architecture-inventory-check.nix {
          pkgs = nixpkgs.legacyPackages.${system};
        };

        microvm-library = import ./tests/microvm-library.nix {
          inherit inputs system;
        };

        formatting = treefmtEval.config.build.check inputs.self;

        actual-pilot = import ./tests/actual-pilot-check.nix {
          inherit nixpkgs system;
        };

        codex-mutable-settings = import ./tests/codex-mutable-settings.nix {
          inherit nixpkgs system;
          homeManager = inputs.hm-stable;
        };

        online-accounts = import ./tests/online-accounts.nix {
          pkgs = nixpkgs.legacyPackages.${system};
          hmStable = inputs.hm-stable;
        };

        google-drive = import ./tests/google-drive.nix {
          pkgs = nixpkgs.legacyPackages.${system};
          hmStable = inputs.hm-stable;
          sopsModule = inputs.sops-nix.homeManagerModules.sops;
        };

        paperless-preparation = import ./tests/paperless-preparation.nix {
          pkgs = nixpkgs.legacyPackages.${system};
          sopsModule = inputs.sops-nix.nixosModules.sops;
        };

        package-scopes =
          let
            cases = import ./tests/package-scopes.nix {
              inherit nixpkgs system;
              hmStable = inputs.hm-stable;
            };
            failures = nixpkgs.lib.concatLists (
              nixpkgs.lib.mapAttrsToList (
                group: tests:
                map (name: "${group}.${name}") (
                  builtins.attrNames (nixpkgs.lib.filterAttrs (_: passed: !passed) tests)
                )
              ) cases
            );
          in
          assert nixpkgs.lib.assertMsg (
            failures == [ ]
          ) "Package scope contracts failed: ${nixpkgs.lib.concatStringsSep ", " failures}";
          nixpkgs.legacyPackages.${system}.runCommand "package-scopes-tests" { } ''
            touch "$out"
          '';

        beets-import = import ./tests/beets-import.nix {
          inherit nixpkgs system;
          hmStable = inputs.hm-stable;
        };

        microvm-borgbackup = import ./tests/microvm-borgbackup.nix {
          pkgs = nixpkgs.legacyPackages.${system};
        };

        security-log-archive = import ./tests/security-log-archive.nix {
          pkgs = nixpkgs.legacyPackages.${system};
        };
        host-access-audit = import ./tests/host-access-audit.nix {
          pkgs = nixpkgs.legacyPackages.${system};
        };
        host-access-audit-runtime = import ./tests/host-access-audit-runtime.nix {
          pkgs = nixpkgs.legacyPackages.${system};
        };

        downloader-sandbox = import ./tests/downloader-sandbox.nix {
          pkgs = nixpkgs.legacyPackages.${system};
          qbittorrentVm = self.nixosConfigurations.qbittorrent-vm;
          sabnzbdVm = self.nixosConfigurations.sabnzbd-vm;
        };
        downloader-sandbox-runtime = import ./tests/downloader-sandbox-runtime.nix {
          pkgs = nixpkgs.legacyPackages.${system};
        };

        host-ingress = import ./tests/host-ingress.nix { pkgs = nixpkgs.legacyPackages.${system}; };
        host-ingress-runtime = import ./tests/host-ingress-runtime.nix {
          pkgs = nixpkgs.legacyPackages.${system};
        };

        execution-audit = import ./tests/execution-audit.nix {
          pkgs = nixpkgs.legacyPackages.${system};
        };

        execution-audit-runtime = import ./tests/execution-audit-runtime.nix {
          pkgs = nixpkgs.legacyPackages.${system};
        };

        security-log-archive-runtime = import ./tests/security-log-archive-runtime.nix {
          pkgs = nixpkgs.legacyPackages.${system};
        };

        cloudflare-metrics =
          nixpkgs.legacyPackages.${system}.runCommand "cloudflare-metrics-tests"
            {
              nativeBuildInputs = [ nixpkgs.legacyPackages.${system}.python3 ];
            }
            ''
              mkdir -p \
                work/modules/services/scripts \
                work/tests/cloudflare_metrics \
                work/dashboards/host/blizzard \
                work/hosts/blizzard/monitoring
              cp ${./modules/services/scripts/cloudflare_metrics.py} work/modules/services/scripts/cloudflare_metrics.py
              cp ${./tests/cloudflare_metrics}/test_*.py work/tests/cloudflare_metrics/
              cp -R ${./tests/cloudflare_metrics}/fixtures work/tests/cloudflare_metrics/
              cp ${./dashboards/host/blizzard/cloudflare-overview.json} work/dashboards/host/blizzard/cloudflare-overview.json
              cp ${./hosts/blizzard/monitoring/cloudflare-alerts.nix} work/hosts/blizzard/monitoring/cloudflare-alerts.nix
              chmod -R u+w work

              cd work
              python -m unittest discover -s tests/cloudflare_metrics -p 'test_*.py'
              touch $out
            '';

        microvm-publication = import ./tests/microvm-publication.nix {
          inherit self VARS;
          inherit (self.nixosConfigurations) blizzard;
          pkgs = nixpkgs.legacyPackages.${system};
        };

        matrix-baseline = import ./tests/matrix-baseline.nix {
          inherit inputs system VARS;
          pkgs = nixpkgs.legacyPackages.${system};
          matrix = self.nixosConfigurations.matrix-synapse-vm;
          blizzard = self.nixosConfigurations.blizzard;
        };

        matrix-whatsapp-lifecycle = import ./tests/matrix-whatsapp-lifecycle.nix {
          pkgs = nixpkgs.legacyPackages.${system};
        };

        matrix-whatsapp-bridge = import ./tests/matrix-whatsapp-bridge.nix {
          inherit VARS;
          pkgs = nixpkgs.legacyPackages.${system};
          matrix = self.nixosConfigurations.matrix-synapse-vm;
          blizzard = self.nixosConfigurations.blizzard;
        };

        blackbox-observability = import ./tests/blackbox-observability.nix {
          blizzard = self.nixosConfigurations.blizzard;
          pkgs = nixpkgs.legacyPackages.${system};
          publicDomain = VARS.domains.public;
        };

        crowdsec-observability = import ./tests/crowdsec-observability.nix {
          inherit (self.nixosConfigurations) blizzard;
          pkgs = nixpkgs.legacyPackages.${system};
        };

        crowdsec-http = import ./tests/crowdsec-http.nix {
          inherit (self.nixosConfigurations) blizzard;
          pkgs = nixpkgs.legacyPackages.${system};
        };

        victoriametrics = import ./tests/victoriametrics.nix {
          inherit (self.nixosConfigurations) blizzard snowfall;
          pkgs = nixpkgs.legacyPackages.${system};
        };

        microvm-lifecycle = import ./tests/microvm-lifecycle.nix {
          inherit inputs;
          pkgs = nixpkgs.legacyPackages.${system};
        };

        microvm-network-policy = import ./tests/microvm-network-policy.nix {
          inherit (nixpkgs) lib;
          inherit (self.nixosConfigurations) blizzard;
          wireguardVm = self.nixosConfigurations.wireguard-vm;
          pkgs = nixpkgs.legacyPackages.${system};
        };

        jellyfin-firewall = import ./tests/jellyfin-firewall.nix {
          pkgs = nixpkgs.legacyPackages.${system};
        };

        jellyfin-microvm = import ./tests/jellyfin-microvm.nix {
          inherit (self.nixosConfigurations) blizzard;
          jellyfinVm = self.nixosConfigurations.jellyfin-vm;
          pkgs = nixpkgs.legacyPackages.${system};
        };

        libvirt-firmware = import ./tests/libvirt-firmware.nix {
          inherit (self.nixosConfigurations) snowfall;
          pkgs = nixpkgs.legacyPackages.${system};
        };

        kwallet-tpm = import ./tests/kwallet-tpm.nix {
          pkgs = nixpkgs.legacyPackages.${system};
        };

        rustdesk-config = import ./tests/rustdesk-config.nix {
          pkgs = nixpkgs.legacyPackages.${system};
          rustdeskPkgs = inputs.nixpkgs-rustdesk.legacyPackages.${system};
        };

        sandfly-target = import ./tests/sandfly-target.nix {
          inherit (self.nixosConfigurations) snowfall blizzard;
          inherit consts;
          pkgs = nixpkgs.legacyPackages.${system};
        };

        sandfly-runtime = import ./tests/sandfly-runtime.nix {
          inherit consts;
          pkgs = nixpkgs.legacyPackages.${system};
        };

        ollama-bindings = import ./tests/ollama-bindings.nix {
          pkgs = nixpkgs.legacyPackages.${system};
        };

        ollama-startup = import ./tests/ollama-startup.nix {
          pkgs = nixpkgs.legacyPackages.${system};
          hmStable = inputs.hm-stable;
          quadlet = inputs.quadlet-nix;
        };

        scrutiny = import ./tests/scrutiny.nix {
          inherit (self.nixosConfigurations) blizzard;
          pkgs = nixpkgs.legacyPackages.${system};
        };

        cross-seed = import ./tests/cross-seed.nix {
          inherit (self.nixosConfigurations) blizzard;
          crossSeedVm = self.nixosConfigurations.cross-seed-vm;
          qbittorrentVm = self.nixosConfigurations.qbittorrent-vm;
          pkgs = nixpkgs.legacyPackages.${system};
        };

        seerr = import ./tests/seerr.nix {
          seerrVm = self.nixosConfigurations.overseerr-vm;
          pkgs = nixpkgs.legacyPackages.${system};
        };

        unpackerr = import ./tests/unpackerr.nix {
          pkgs = nixpkgs.legacyPackages.${system};
        };

        service-families = import ./tests/service-families.nix {
          inherit inputs system;
          configurations = self.nixosConfigurations;
          inherit (self.nixosConfigurations) blizzard;
          pkgs = nixpkgs.legacyPackages.${system};
        };

        grafana-oidc = import ./tests/grafana-oidc.nix {
          pkgs = nixpkgs.legacyPackages.${system};
          sopsModule = inputs.sops-nix.nixosModules.sops;
        };

        grafana-plugins = import ./tests/grafana-plugins.nix {
          pkgs = nixpkgs.legacyPackages.${system};
        };

        identity-oidc = import ./tests/identity-oidc.nix {
          pkgs = nixpkgs.legacyPackages.${system};
        };

        grafana-alerts = import ./tests/grafana-alerts.nix {
          inherit (self.nixosConfigurations) blizzard;
          pkgs = nixpkgs.legacyPackages.${system};
        };

        persistence-recovery-runtime = import ./tests/persistence-recovery-runtime.nix {
          pkgs = nixpkgs.legacyPackages.${system};
        };

        user-accounts = import ./tests/user-accounts.nix {
          inherit (self.nixosConfigurations) kaizer snowfall;
          inherit VARS;
          pkgs = nixpkgs.legacyPackages.${system};
        };

        user-registry = import ./tests/user-registry.nix {
          pkgs = nixpkgs.legacyPackages.${system};
        };

        role-defaults = import ./tests/role-defaults.nix {
          pkgs = nixpkgs.legacyPackages.${system};
        };

        kde-options = import ./tests/kde-options.nix {
          pkgs = nixpkgs.legacyPackages.${system};
          hmStable = inputs.hm-stable;
        };
      };

      devShells.${system}.default = nixpkgs.legacyPackages.${system}.mkShell {
        packages = with nixpkgs.legacyPackages.${system}; [
          nil
          nixfmt
          deadnix
          statix
          sops
          ssh-to-age
        ];
      };
    };
}
