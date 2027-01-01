{
  description = "NixOS configuration with auto-imported modules";

  inputs = {
    # Keep the fork until our primary channel includes the DRM build and Plasma Login fix.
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
      inherit (nixpkgs) lib;
      pkgs = nixpkgs.legacyPackages.${system};
      rustdeskPkgs = inputs.nixpkgs-rustdesk.legacyPackages.${system};
      hmStable = inputs.hm-stable;
      sopsModule = inputs.sops-nix.nixosModules.sops;
      deployLib = inputs.deploy-rs.lib.${system};
      deploy-rs = inputs.deploy-rs.packages.${system}.deploy-rs;
      deployApp = pkgs.writeShellApplication {
        name = "deploy-blizzard";
        text = ''
          revision=${lib.escapeShellArg (self.rev or "")}
          if [[ -z "$revision" || $# -ne 2 || $1 != --checked-revision || $2 != "$revision" ]]; then
            echo "Run from a clean checkout with --checked-revision <full SHA validated separately>" >&2
            exit 2
          fi
          # The default preflight builds deploy-activate (and Blizzard) locally.
          # Keep the validated commit pinned when deploy-rs re-evaluates the flake.
          exec ${deploy-rs}/bin/deploy --skip-checks "git+file:.?rev=$revision#blizzard"
        '';
      };

      physicalHosts = builtins.fromJSON (builtins.readFile ./lib/physical-hosts.json);
      configurations = self.nixosConfigurations;
      inherit (configurations) blizzard kaizer snowfall;
      matrix = configurations.matrix-synapse-vm;
      qbittorrentVm = configurations.qbittorrent-vm;

      VARS = import nix-secrets.vars.varsFile;
      consts = import ./lib/constants.nix;
      deployChecks = deployLib.deployChecks self.deploy;
      treefmtEval = inputs.treefmt-nix.lib.evalModule pkgs ./treefmt.nix;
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
        lib.nixosSystem {
          inherit system;
          modules = [
            ./system-loader.nix
            ./host-loader.nix
            inputs.disko.nixosModules.disko
            hmStable.nixosModules.home-manager
            sopsModule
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
        inherit physicalHosts mkHost microvmConfigurations;
      };

      formatter.${system} = treefmtEval.config.build.wrapper;
      deploy.nodes.blizzard = import ./lib/blizzard-deployment.nix {
        inherit deployLib;
        configuration = blizzard;
        hostname = consts.tailscale.hosts.blizzard.ipv4;
        sshUser = VARS.users.zeno.user;
      };
      apps.${system}.deploy = {
        type = "app";
        program = lib.getExe deployApp;
      };
      packages.${system} = {
        inherit deploy-rs;
        security-log-archive = pkgs.callPackage ./packages/security-log-archive { };
        deployment-record = pkgs.callPackage ./packages/deployment-record { };
      };
      checks.${system} = {
        inherit (deployChecks) deploy-schema;
        deploy-activate =
          let
            # A target can still delegate a remote build through its own daemon.
            distributedHosts = builtins.filter (
              name:
              let
                inherit (configurations.${name}.config) nix;
              in
              nix.distributedBuilds || nix.buildMachines != [ ] || nix.sshServe.enable
            ) physicalHosts;
          in
          assert lib.assertMsg (distributedHosts == [ ])
            "Unexpected distributed builders or Nix SSH serving on ${lib.concatStringsSep ", " distributedHosts}";
          deployChecks.deploy-activate;
        controlled-deployment = import ./tests/controlled-deployment.nix {
          inherit pkgs;
          deployInput = inputs.deploy-rs;
        };
        deployment-provenance = import ./tests/deployment-provenance.nix { inherit pkgs; };
        architecture-inventory = import ./tests/architecture-inventory-check.nix { inherit pkgs; };

        microvm-library = import ./tests/microvm-library.nix {
          inherit inputs system;
        };

        formatting = treefmtEval.config.build.check inputs.self;

        snowfall-guest =
          let
            fixture = import ./tests/snowfall-guest.nix;
            python = pkgs.python3.withPackages (ps: [ ps.vdf ]);
          in
          builtins.deepSeq fixture (
            pkgs.runCommand "snowfall-guest" { } ''
              test -e ${fixture.runtime}
              mkdir -p tests hosts/snowfall/guest
              cp ${./tests/snowfall_guest_seed.py} tests/snowfall_guest_seed.py
              cp ${./hosts/snowfall/guest/seed.py} hosts/snowfall/guest/seed.py
              ${python}/bin/python3 -I tests/snowfall_guest_seed.py --portable -v
              touch "$out"
            ''
          );

        actual-pilot = import ./tests/actual-pilot-check.nix {
          inherit nixpkgs system;
        };

        codex-mutable-settings = import ./tests/codex-mutable-settings.nix {
          inherit nixpkgs system;
          homeManager = hmStable;
        };

        online-accounts = import ./tests/online-accounts.nix {
          inherit pkgs hmStable;
        };

        google-drive = import ./tests/google-drive.nix {
          inherit pkgs hmStable;
          sopsModule = inputs.sops-nix.homeManagerModules.sops;
        };

        paperless-preparation = import ./tests/paperless-preparation.nix {
          inherit pkgs sopsModule;
        };

        package-scopes =
          let
            cases = import ./tests/package-scopes.nix {
              inherit nixpkgs system hmStable;
            };
            failures = lib.concatLists (
              lib.mapAttrsToList (
                group: tests:
                map (name: "${group}.${name}") (builtins.attrNames (lib.filterAttrs (_: passed: !passed) tests))
              ) cases
            );
          in
          assert lib.assertMsg (
            failures == [ ]
          ) "Package scope contracts failed: ${lib.concatStringsSep ", " failures}";
          pkgs.runCommand "package-scopes-tests" { } ''
            touch "$out"
          '';

        beets-import = import ./tests/beets-import.nix {
          inherit nixpkgs system hmStable;
        };

        microvm-borgbackup = import ./tests/microvm-borgbackup.nix { inherit pkgs; };

        security-log-archive = import ./tests/security-log-archive.nix { inherit pkgs; };
        host-access-audit = import ./tests/host-access-audit.nix { inherit pkgs; };
        host-access-audit-runtime = import ./tests/host-access-audit-runtime.nix { inherit pkgs; };

        downloader-sandbox = import ./tests/downloader-sandbox.nix {
          inherit pkgs qbittorrentVm;
          sabnzbdVm = configurations.sabnzbd-vm;
        };
        downloader-sandbox-runtime = import ./tests/downloader-sandbox-runtime.nix { inherit pkgs; };

        host-ingress = import ./tests/host-ingress.nix { inherit pkgs; };
        host-ingress-runtime = import ./tests/host-ingress-runtime.nix { inherit pkgs; };

        execution-audit = import ./tests/execution-audit.nix { inherit pkgs; };

        execution-audit-runtime = import ./tests/execution-audit-runtime.nix { inherit pkgs; };

        security-log-archive-runtime = import ./tests/security-log-archive-runtime.nix { inherit pkgs; };

        cloudflare-metrics =
          pkgs.runCommand "cloudflare-metrics-tests"
            {
              nativeBuildInputs = [ pkgs.python3 ];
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
          inherit
            self
            VARS
            blizzard
            pkgs
            ;
        };

        matrix-baseline = import ./tests/matrix-baseline.nix {
          inherit
            inputs
            system
            VARS
            pkgs
            matrix
            blizzard
            ;
        };

        matrix-whatsapp-lifecycle = import ./tests/matrix-whatsapp-lifecycle.nix { inherit pkgs; };

        matrix-whatsapp-bridge = import ./tests/matrix-whatsapp-bridge.nix {
          inherit
            VARS
            pkgs
            matrix
            blizzard
            ;
        };

        blackbox-observability = import ./tests/blackbox-observability.nix {
          inherit blizzard pkgs;
          publicDomain = VARS.domains.public;
        };

        crowdsec-observability = import ./tests/crowdsec-observability.nix {
          inherit blizzard pkgs;
        };

        crowdsec-http = import ./tests/crowdsec-http.nix {
          inherit blizzard pkgs;
        };

        victoriametrics = import ./tests/victoriametrics.nix {
          inherit blizzard snowfall pkgs;
        };

        microvm-lifecycle = import ./tests/microvm-lifecycle.nix {
          inherit inputs pkgs;
        };

        microvm-network-policy = import ./tests/microvm-network-policy.nix {
          inherit lib blizzard pkgs;
          wireguardVm = configurations.wireguard-vm;
        };

        jellyfin-firewall = import ./tests/jellyfin-firewall.nix { inherit pkgs; };

        jellyfin-microvm = import ./tests/jellyfin-microvm.nix {
          inherit blizzard pkgs;
          jellyfinVm = configurations.jellyfin-vm;
        };

        libvirt-firmware = import ./tests/libvirt-firmware.nix {
          inherit snowfall pkgs;
        };

        kwallet-tpm = import ./tests/kwallet-tpm.nix { inherit pkgs; };

        yubikey = import ./tests/yubikey.nix { inherit pkgs snowfall VARS; };

        rustdesk-config = import ./tests/rustdesk-config.nix { inherit pkgs rustdeskPkgs; };
        rustdesk-greeter = rustdeskPkgs.rustdesk-flutter.tests.greeter;

        sandfly-target = import ./tests/sandfly-target.nix {
          inherit
            snowfall
            blizzard
            consts
            pkgs
            ;
        };

        sandfly-runtime = import ./tests/sandfly-runtime.nix {
          inherit consts pkgs;
        };

        ollama-bindings = import ./tests/ollama-bindings.nix { inherit pkgs; };

        ollama-startup = import ./tests/ollama-startup.nix {
          inherit pkgs hmStable;
          quadlet = inputs.quadlet-nix;
        };

        scrutiny = import ./tests/scrutiny.nix {
          inherit blizzard pkgs;
        };

        cross-seed = import ./tests/cross-seed.nix {
          inherit blizzard qbittorrentVm pkgs;
          crossSeedVm = configurations.cross-seed-vm;
        };

        seerr = import ./tests/seerr.nix {
          seerrVm = configurations.overseerr-vm;
          inherit pkgs;
        };

        unpackerr = import ./tests/unpackerr.nix { inherit pkgs; };

        service-families = import ./tests/service-families.nix {
          inherit
            inputs
            system
            configurations
            blizzard
            pkgs
            ;
        };

        grafana-oidc = import ./tests/grafana-oidc.nix {
          inherit pkgs sopsModule;
        };

        grafana-plugins = import ./tests/grafana-plugins.nix { inherit pkgs; };

        identity-oidc = import ./tests/identity-oidc.nix { inherit pkgs; };

        grafana-alerts = import ./tests/grafana-alerts.nix {
          inherit blizzard pkgs;
        };

        persistence-recovery-runtime = import ./tests/persistence-recovery-runtime.nix { inherit pkgs; };

        user-accounts = import ./tests/user-accounts.nix {
          inherit
            kaizer
            snowfall
            VARS
            pkgs
            ;
        };

        user-registry = import ./tests/user-registry.nix { inherit pkgs; };

        role-defaults = import ./tests/role-defaults.nix { inherit pkgs; };

        kde-options = import ./tests/kde-options.nix {
          inherit pkgs hmStable;
        };
      };

      devShells.${system}.default = pkgs.mkShell {
        packages = with pkgs; [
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
