{ pkgs }:
let
  inherit (pkgs) lib;
  consts = import ../lib/constants.nix;
  prometheus =
    (import ../hosts/blizzard/monitoring/prometheus.nix {
      inherit consts lib;
      config = { };
      self = { };
    }).sys.services.prometheus;
  VARS.domains.public = "example.invalid";
  hostJellyfin = import ../vms/jellyfin-settings.nix;
  hostMicrovm =
    (import ../hosts/blizzard/virtualisation/microvms.nix {
      inherit
        consts
        VARS
        lib
        pkgs
        ;
      self = { };
      jellyfinSettings = hostJellyfin;
    }).sys.virtualisation.microvm;
  vmDomain = "apps.example.invalid";
  grafanaDomain = "fixture-metrics.example.invalid";
  prometheusPort = 19090;
  registry = import ../vms/vm-registry.nix { inherit consts; };
  endpoint = name: "${registry.${name}.ip}:${toString registry.${name}.port}";
  integrationCards = {
    github = [
      "GitHub inbox"
      "Recent CI failures"
    ];
    gitea = [ "Gitea inbox" ];
    jellyfin = [
      "Now playing"
      "Recently added"
    ];
    seerr = [
      "Requests"
      "Recent requests"
    ];
    immich = [ "Immich library" ];
    sabnzbd = [ "SABnzbd queue" ];
    qbittorrent = [ "Active downloads" ];
    sonarr = [ "Episodes this week" ];
    radarr = [ "Films this week" ];
  };
  all = builtins.attrNames integrationCards;
  apiVMs = [
    "gitea"
    "sonarr"
    "radarr"
    "overseerr"
    "immich"
    "sabnzbd"
    "qbittorrent"
    "jellyfin"
  ];
  instances =
    lib.genAttrs
      (
        apiVMs
        ++ [
          "searx"
          "pocket-id"
          "readarr"
          "bazarr"
          "prowlarr"
        ]
      )
      (name: {
        enable = true;
        publication = {
          enable =
            !builtins.elem name [
              "qbittorrent"
              "jellyfin"
            ];
          hostname = if name == "searx" then "search" else name;
        };
      });
  ready = {
    vmServiceReady = true;
    vpsIPv4 = "192.0.2.1";
  };
  glanceHost = ../hosts/blizzard/services/glance.nix;
  fixture =
    {
      integrations ? all,
      pages ? null,
      unprivilegedStart ? 1024,
      microvmEnabled ? true,
      vmInstances ? instances,
      canonicalDomain ? vmDomain,
      jellyfinSettings ? ready,
      prometheusAddress ? prometheus.listenAddress,
      prometheusExternalUrl ? null,
      prometheusFlags ? [ ],
      grafanaEnabled ? true,
      grafanaPublished ? true,
      grafanaSubPath ? null,
      priceArea ? "NO1",
    }:
    let
      inputs.nix-secrets = {
        secrets = lib.optionalAttrs (integrations != null) { glanceFile = "fixture.yaml"; };
        glanceIntegrations = integrations;
      };
      system = import (pkgs.path + "/nixos/lib/eval-config.nix") {
        inherit pkgs;
        system = pkgs.stdenv.hostPlatform.system;
        specialArgs = {
          inherit
            inputs
            consts
            VARS
            jellyfinSettings
            ;
        };
        modules = [
          ../modules/services/electricity-price-exporter.nix
          ../modules/services/glance.nix
          ../modules/services/grafana.nix
          ../modules/services/prometheus.nix
          ../modules/services/traefik.nix
          ../modules/security/secrets.nix
          glanceHost
          {
            system.stateVersion = "24.11";
            boot.kernel.sysctl."net.ipv4.ip_unprivileged_port_start" = unprivilegedStart;
          }
          {
            options.sys = {
              virtualisation.microvm = {
                enable = lib.mkOption { default = microvmEnabled; };
                instances = lib.mkOption { default = vmInstances; };
                publication.canonicalDomain = lib.mkOption { default = canonicalDomain; };
              };
            };
            config.services = {
              glance.settings.pages = lib.mkIf (pages != null) (lib.mkForce pages);
              traefik.enable = true;
              prometheus.extraFlags = prometheusFlags;
            };
            config.sys = {
              services = {
                electricityPriceExporter = { inherit priceArea; };
                grafana = {
                  enable = grafanaEnabled;
                  domain = grafanaDomain;
                  subPath = grafanaSubPath;
                  reverseProxy = {
                    enable = grafanaPublished;
                    domain = grafanaDomain;
                  };
                };
                prometheus = {
                  enable = true;
                  port = prometheusPort;
                  listenAddress = prometheusAddress;
                  webExternalUrl = prometheusExternalUrl;
                };
                glance =
                  (import ../hosts/blizzard/services/productivity.nix { inherit VARS consts; }).sys.services.glance;
              };
              secrets.glanceFiles = bridge.sys.secrets.glanceFiles or { };
            };
          }
        ];
      };
      cfg = system.config.sys.services.glance;
      http = system.config.services.traefik.dynamicConfigOptions.http;
      inherit (http.routers.glance) middlewares;
      # Exercise the real declaration and path mapping without accessing SOPS.
      bridge = import ../modules/core/sops.nix {
        inherit lib inputs pkgs;
        config = {
          networking.hostName = "blizzard";
          sys.services.glance = cfg;
          services.borgbackup.jobs = { };
          sops = {
            placeholder = { };
            secrets = lib.genAttrs (builtins.attrNames bridge.sops.secrets) (name: {
              path = "./${name}";
            });
          };
        };
      };
    in
    {
      # Only evaluate assertions from Blizzard's Glance module.
      failedAssertions =
        lib.concatMap (definition: map (a: a.message) (builtins.filter (a: !a.assertion) definition.value))
          (
            builtins.filter (
              definition: definition.file == toString glanceHost
            ) system.options.assertions.definitionsWithLocations
          );
      inherit (system.config.systemd.services) glance;
      backend = http.services.${http.routers.glance.service}.loadBalancer.servers;
      prometheusCommand = system.config.systemd.services.prometheus.serviceConfig.ExecStart;
      inherit (system.config.services.grafana.provision.datasources.settings) datasources;
      inherit (cfg) secretNames;
      inherit middlewares priceArea;
      csp = http.middlewares.${builtins.head middlewares}.headers.contentSecurityPolicy;
      inherit (system.config.services.glance) package settings;
      inherit (bridge.sops) secrets;
    };
  installer = "sops-install-secrets.service";
  staged = fixture { integrations = null; };
  base = fixture { integrations = [ ]; };
  guest = fixture { integrations = [ "jellyfin" ]; };
  full = fixture { integrations = all ++ [ "grafana" ]; };
  # Rename before the host computes the CSP, keeping the original route.
  renamed = fixture {
    pages = map (
      page: if page.slug == "news" then page // { name = "Daily News"; } else page
    ) full.settings.pages;
  };
  hostDisabled = fixture { microvmEnabled = false; };
  localOnly = fixture {
    canonicalDomain = null;
    jellyfinSettings = ready // {
      vpsIPv4 = null;
    };
  };
  checkThreshold =
    integrations:
    let
      failuresAt =
        unprivilegedStart: (fixture { inherit integrations unprivilegedStart; }).failedAssertions;
    in
    failuresAt 604 == [ "Glance requires a privileged IPv4 loopback listener." ]
    && failuresAt 605 == [ ];
  checkListener =
    cfg:
    let
      inherit (cfg.settings.server) host port;
      unit = cfg.glance.serviceConfig;
    in
    host == "127.0.0.1"
    && port == 604
    && !cfg.settings.server.proxied
    && cfg.failedAssertions == [ ]
    && cfg.backend == [ { url = "http://${host}:${toString port}"; } ]
    && unit.DynamicUser
    && !unit.PrivateUsers
    && unit.AmbientCapabilities == [ "CAP_NET_BIND_SERVICE" ]
    && unit.CapabilityBoundingSet == unit.AmbientCapabilities
    && unit.SocketBindAllow == "ipv4:tcp:${toString port}"
    && unit.SocketBindDeny == "any";
  # A stale selection must never provision a bearer token for the HTTP listener,
  # even while the Grafana service is configured and enabled.
  stale = fixture {
    integrations = [
      "github"
      "grafana"
    ];
  };
  githubOnly = fixture { integrations = [ "github" ]; };
  checkNoGrafanaLinks =
    cfg:
    let
      metrics = c: builtins.filter (w: w ? options.query) (widgetsOf c);
    in
    !(lib.hasInfix grafanaDomain (builtins.toJSON cfg.settings.pages))
    && !lib.any (w: (w.title or "") == "Grafana") (widgetsOf cfg)
    && !lib.any (link: link.title == "Grafana") (linksOf (widgetsOf cfg))
    && metrics cfg == map (w: removeAttrs w [ "title-url" ]) (metrics base);
  checkGrafanaDisabled =
    integrations:
    let
      cfg = fixture {
        inherit integrations;
        grafanaEnabled = false;
      };
    in
    cfg.secretNames == base.secretNames ++ [ "github_token" ]
    && !(cfg.secrets ? "glance/grafana_token")
    && cardTitles (widgetsOf cfg) == sorted integrationCards.github
    && checkNoGrafanaLinks cfg
    && !(cfg.glance.serviceConfig ? BindReadOnlyPaths)
    && !(cfg.glance.environment ? GODEBUG);
  prometheusExternalUrl = "https://metrics.example.invalid/prometheus/";
  prefixed = fixture {
    inherit prometheusExternalUrl;
    grafanaSubPath = "/grafana/";
    priceArea = "NO2";
  };
  prometheusRoot = "http://${prometheus.listenAddress}:${toString prometheusPort}";
  host = fixture {
    microvmEnabled = hostMicrovm.enable;
    vmInstances = hostMicrovm.instances;
    inherit (hostMicrovm.publication) canonicalDomain;
    jellyfinSettings = hostJellyfin;
  };
  pageWidgets = page: lib.concatMap (column: column.widgets) page.columns;
  widgetsOf = cfg: lib.concatMap pageWidgets cfg.settings.pages;
  # Prometheus query cards are present regardless of the optional integrations.
  optionalCards = builtins.filter (w: w.type == "custom-api" && !(w ? options.query));
  sorted = builtins.sort builtins.lessThan;
  cardTitles = widgets: sorted (map (w: w.title) (optionalCards widgets));
  checkSingleIntegration =
    name:
    let
      cfg = fixture { integrations = [ name ]; };
      widgets = widgetsOf cfg;
      native = builtins.filter (w: w.type == "releases" || w.type == "repository") widgets;
      key =
        if
          builtins.elem name [
            "github"
            "gitea"
          ]
        then
          "${name}_token"
        else
          "${name}_api_key";
      secret = {
        _secret = "./glance/${key}";
      };
      checkSecret = w: w.options.key == secret;
    in
    builtins.deepSeq cfg.settings.pages (
      lib.assertMsg (
        cfg.secretNames == base.secretNames ++ [ key ]
        && cardTitles widgets == sorted integrationCards.${name}
        && lib.all checkSecret (optionalCards widgets)
        && builtins.length native == 3
        && lib.all (w: if name == "github" then w.token == secret else !(w ? token)) native
      ) "Unexpected Glance widgets or secret references with only ${name} enabled"
    );
  metricUrls =
    cfg:
    let
      widgets = widgetsOf cfg;
    in
    lib.unique (map (w: w.options.url) (builtins.filter (w: w ? options.query) widgets));
  checkPrometheus =
    prometheusAddress:
    let
      cfg = fixture { inherit prometheusAddress; };
      target = "${prometheusAddress}:19090";
    in
    builtins.elem "--web.listen-address=${target}" (lib.splitString " " cfg.prometheusCommand)
    && lib.any (ds: ds.name == "Prometheus" && ds.url == "http://${target}") cfg.datasources
    && metricUrls cfg == [ "http://${target}/api/v1/query" ];
  rejectsPrometheus =
    prometheusAddress:
    let
      cfg = fixture { inherit prometheusAddress; };
    in
    !(builtins.tryEval (builtins.deepSeq (metricUrls cfg) true)).success;
  requestsFor =
    widgets: name:
    builtins.filter (w: lib.hasInfix "http://${endpoint name}/" (w.template or "")) widgets;
  linksOf =
    widgets:
    lib.concatMap (w: (w.sites or [ ]) ++ lib.concatMap (g: g.links) (w.groups or [ ])) widgets;
  # The offline renderer substitutes native widgets, so check their contents here.
  checkLayout =
    cfg:
    let
      populated =
        w:
        (w.type != "monitor" || w.sites != [ ])
        && (w.type != "bookmarks" || (w.groups != [ ] && lib.all (g: g.links != [ ]) w.groups));
    in
    lib.all (
      page:
      lib.any (column: column.size == "full") page.columns
      && lib.all (column: column.widgets != [ ] && lib.all populated column.widgets) page.columns
    ) cfg.settings.pages;
  dashboards =
    (import ../hosts/blizzard/monitoring/grafana.nix {
      inherit
        pkgs
        lib
        consts
        VARS
        ;
      config = { };
    }).sys.services.grafana.provision.dashboards;
  checkDashboards =
    cfg: prefix:
    let
      widgets = widgetsOf cfg;
      root = "https://${grafanaDomain}${prefix}";
      alertRules = "${root}/alerting/list";
      homelab = lib.findFirst (page: page.name == "Homelab") null cfg.settings.pages;
      bookmarks = linksOf (builtins.filter (w: (w.title or "") == "Grafana") (pageWidgets homelab));
      matches =
        label: title: file:
        let
          inherit (lib.importJSON file) uid;
          url = "${root}/d/${uid}";
          cards = builtins.filter (w: (w.title or "") == title) widgets;
        in
        cards != [ ]
        && lib.all (card: (card.title-url or null) == url) cards
        && lib.any (link: link.title == label && link.url == url) bookmarks;
    in
    lib.any (link: link.title == "Grafana" && link.url == root) (linksOf widgets)
    && lib.any (link: link.title == "Alert rules" && link.url == alertRules) bookmarks
    && matches "Storage" "ZFS" dashboards.zfs-overview
    && matches "Power" "Blizzard" dashboards.power-consumption
    && matches "UPS" "Eaton UPS" dashboards.ups-monitoring
    && matches "Electricity" "${cfg.priceArea} · NOK/kWh" dashboards.electricity-prices
    && matches "Media" "Library & queues" dashboards.arr-services;
  jellyfinUrl = "https://jellyfin.example.invalid";
  checkJellyfin =
    settings: expectedRequests: public:
    let
      cfg = fixture { jellyfinSettings = settings; };
      widgets = widgetsOf cfg;
      requests = requestsFor widgets "jellyfin";
      links = builtins.filter (link: link.title == "Jellyfin") (linksOf widgets);
    in
    builtins.length requests == expectedRequests
    && lib.all (w: (w.title-url or null) == (if public then jellyfinUrl else null)) requests
    && (if public then links != [ ] && lib.all (link: link.url == jellyfinUrl) links else links == [ ]);
  # Keep every guest declared and every integration selected while the host is off.
  checkHostDisabled =
    let
      widgets = widgetsOf hostDisabled;
      rendered = builtins.toJSON hostDisabled.settings.pages;
    in
    !(lib.hasInfix vmDomain rendered || lib.hasInfix jellyfinUrl rendered)
    && lib.all (name: !(lib.hasInfix (endpoint name) rendered)) (builtins.attrNames instances)
    && checkLayout hostDisabled
    && !lib.any (w: w.type == "monitor") widgets
    && cardTitles widgets == sorted integrationCards.github
    && checkDashboards hostDisabled "";
  # With no public guest routes, every selected local API must still be visible.
  checkLocalOnly =
    let
      widgets = widgetsOf localOnly;
    in
    checkLayout localOnly
    && !lib.any (w: w.type == "monitor") widgets
    && cardTitles widgets == sorted (lib.concatMap (name: integrationCards.${name}) all)
    && lib.all (w: !(w ? title-url)) (lib.concatMap (requestsFor widgets) apiVMs)
    && checkDashboards localOnly "";
  checkDisabled =
    disabled:
    let
      cfg = fixture {
        vmInstances = instances // {
          ${disabled} = instances.${disabled} // {
            enable = false;
          };
        };
      };
      widgets = widgetsOf cfg;
      rendered = builtins.toJSON cfg.settings.pages;
      publicUrl =
        if disabled == "jellyfin" then
          jellyfinUrl
        else
          "https://${instances.${disabled}.publication.hostname}.${vmDomain}";
    in
    !(lib.hasInfix "http://${endpoint disabled}" rendered)
    && !(lib.hasInfix publicUrl rendered)
    && lib.all (name: name == disabled || requestsFor widgets name != [ ]) apiVMs;
  checkUnpublished =
    enable: hostname:
    let
      overrides = lib.genAttrs (apiVMs ++ [ "searx" ]) (
        name:
        instances.${name}
        // {
          inherit enable;
          publication = {
            enable = false;
            inherit hostname;
          };
        }
      );
      cfg = fixture { vmInstances = instances // overrides; };
      rendered = builtins.toJSON cfg.settings.pages;
      widgets = widgetsOf cfg;
      favourites = linksOf (builtins.filter (w: (w.title or "") == "Favourites") widgets);
      checkVM =
        name:
        let
          requests = requestsFor widgets name;
        in
        if enable then
          requests != [ ]
          && lib.all (w: if name == "jellyfin" then w.title-url == jellyfinUrl else !(w ? title-url)) requests
        else
          !(lib.hasInfix "http://${endpoint name}" rendered);
    in
    !(lib.hasInfix "retired.${vmDomain}" rendered)
    && !(lib.any (widget: widget.type == "search") widgets)
    && !(lib.any (link: link.title == "SearXNG") (linksOf widgets))
    && checkLayout cfg
    && map (link: link.title) favourites == lib.optional enable "Jellyfin" ++ [ "Pocket ID" ]
    && checkDashboards cfg ""
    && lib.all checkVM apiVMs;
  invalidAddresses = [
    "0.0.0.0"
    "192.0.2.1"
    "127.0.0.1.example.invalid"
  ];
  utils = import (pkgs.path + "/nixos/lib/utils.nix") {
    inherit pkgs lib;
    config = { };
  };
  validate = name: cfg: ''
    ${utils.genJqSecretsReplacementSnippet cfg.settings "${name}.json"}
    glance --config ${name}.json config:validate
  '';
  render = name: cfg: ''
    ${validate name cfg}
    # The offline renderer replaces native widgets before they can contact GitHub.
    jq -e --arg search "https://search.${vmDomain}" --arg fixture "${name}" \
      --rawfile secretKey glance/secret_key --rawfile passwordHash glance/password_hash '
      [.pages[].columns[].widgets[]] as $widgets |
      def checkGithubWidgets($type; $count):
        [$widgets[] | select(.type == $type)] |
        (length == $count and all(.[];
          if $fixture == "base" then has("token") | not
          else .token == "synthetic-github_token" end
        )) or error("\($fixture): unexpected \($type) widget count or GitHub token");
      checkGithubWidgets("releases"; 2) and
      # NixOS/nix publishes tags only. A missing latest release triggers retries for the whole widget.
      ([.pages[] | .slug as $page | .columns[].widgets[] | select(.type == "releases") |
        {page: $page, repos: .repositories}] |
        map(.page) == ["home", "development"] and
        all(.[]; .repos == [
          "glanceapp/glance", "Jellyfin/jellyfin", "immich-app/immich", "seerr-team/seerr",
          "traefik/traefik", "grafana/grafana", "prometheus/prometheus"
        ]) or error("\($fixture): unexpected release sources")) and
      checkGithubWidgets("repository"; 1) and
      ([.pages[].name] == ["Home","Homelab","Media","Development","News","Finance"]) and
      ([.pages[].slug] == ["home","homelab","media","development","news","finance"]) and
      (.auth["secret-key"] == ($secretKey | rtrimstr("\n"))
        or error("\($fixture): unexpected signing key")) and
      (.auth.users == {"admin": {"password-hash": ($passwordHash | rtrimstr("\n"))}}
        or error("\($fixture): unexpected Glance users")) and
      all($widgets[]; .type != "search") and
      ([.pages[0].columns[].widgets[].groups[]?.links[] | select(.title == "SearXNG").url] == [$search]) and
      (all(.pages[:2][]; any(.columns[].widgets[].sites[]?;
        .title == "SearXNG" and .url == $search and ."check-url" == "http://${endpoint "searx"}/healthz"))
        or error("\($fixture): expected SearXNG health checks on Home and Homelab")) and
      all($widgets[].sites[]? | select(.title != "SearXNG");
        (."check-url" | endswith("/healthz") | not)
        or error("\($fixture): unexpected /healthz probe for \(.title)")) and
      (.server.proxied == false and .server.host == "127.0.0.1" and .server.port == ${toString cfg.settings.server.port}) and
      (.pages[0].columns[2].widgets[0] | .location == "Fixture, Test" and ."hide-location") and
      ([.. | objects | select(has("_secret"))] | length == 0)' ${name}.json
  '';
in
assert staged.secretNames == [ ] && (builtins.head staged.settings.pages).name == "Calendar";
assert !(staged.settings ? auth);
assert !(lib.any (lib.hasPrefix "glance/") (builtins.attrNames staged.secrets));
assert checkThreshold null && checkThreshold [ ];
assert lib.all checkListener [
  staged
  base
  full
  prefixed
];
assert
  base.secretNames == [
    "secret_key"
    "password_hash"
    "weather_location"
  ];
assert
  !(builtins.elem installer staged.glance.after || builtins.elem installer staged.glance.requires);
assert lib.all
  (cfg: builtins.elem installer cfg.glance.after && builtins.elem installer cfg.glance.requires)
  [
    base
    full
  ];
assert !(base.glance.serviceConfig ? BindReadOnlyPaths);
assert !(stale.secrets ? "glance/grafana_token");
assert stale.secretNames == githubOnly.secretNames;
assert stale.settings.pages == githubOnly.settings.pages;
assert !(stale.glance.serviceConfig ? BindReadOnlyPaths);
assert checkGrafanaDisabled [ "github" ];
assert checkGrafanaDisabled [
  "github"
  "grafana"
];
assert checkNoGrafanaLinks (fixture {
  grafanaPublished = false;
});
assert lib.all checkSingleIntegration all;
assert !(guest.glance.serviceConfig ? BindReadOnlyPaths);
assert !(guest.glance.environment ? GODEBUG);
assert lib.all
  (
    cfg:
    lib.all (name: builtins.elem name cfg.glance.serviceConfig.UnsetEnvironment) [
      "HTTP_PROXY"
      "http_proxy"
    ]
  )
  [
    guest
    full
  ];
assert checkDashboards base "";
assert checkDashboards full "";
assert checkDashboards prefixed "/grafana";
assert checkPrometheus "127.0.0.2";
assert checkPrometheus "[::1]";
assert lib.hasInfix "--web.external-url=${prometheusExternalUrl}" prefixed.prometheusCommand;
assert metricUrls prefixed == [ "${prometheusRoot}/prometheus/api/v1/query" ];
assert
  metricUrls (fixture {
    prometheusFlags = [
      "--web.external-url=https://metrics.example.invalid:8443/stats?view=main#graphs"
    ];
  }) == [ "${prometheusRoot}/stats/api/v1/query" ];
assert
  metricUrls (fixture {
    inherit prometheusExternalUrl;
    prometheusFlags = [ "--web.route-prefix=/" ];
  }) == [ "${prometheusRoot}/api/v1/query" ];
assert
  metricUrls (fixture {
    inherit prometheusExternalUrl;
    prometheusFlags = [
      "--web.route-prefix"
      "internal/metrics/"
    ];
  }) == [ "${prometheusRoot}/internal/metrics/api/v1/query" ];
assert lib.all rejectsPrometheus (
  invalidAddresses
  ++ [
    "::1"
    "[::]"
    "[::2]"
  ]
);
assert lib.all (hostname: checkUnpublished true hostname && checkUnpublished false hostname) [
  null
  "retired"
];
# Smoke-test the actual inventory without requiring any particular publication.
assert builtins.deepSeq host.settings.pages (builtins.length host.settings.pages == 6);
assert checkHostDisabled;
assert checkLocalOnly;
assert lib.all checkDisabled (apiVMs ++ [ "searx" ]);
assert lib.any (w: (w.title-url or null) == "https://gitea.${vmDomain}/notifications") (
  requestsFor (widgetsOf full) "gitea"
);
assert !(lib.any (link: link.title == "qBittorrent") (linksOf (widgetsOf full)));
assert checkJellyfin (ready // { vmServiceReady = false; }) 0 false;
assert checkJellyfin (ready // { vpsIPv4 = null; }) 2 false;
assert checkJellyfin ready 2 true;
# The calendar and authenticated pages share the middleware name, but allow different scripts.
assert lib.all (cfg: cfg.middlewares == [ "glance-headers" ]) [
  staged
  base
  full
  prefixed
];
assert base.csp == full.csp && prefixed.csp == full.csp;
assert lib.any (page: page.slug == "news" && page.name == "Daily News") renamed.settings.pages;
assert renamed.csp == full.csp;
assert builtins.length full.secretNames == 3 + builtins.length all;
assert lib.all (
  key:
  let
    entry = full.secrets."glance/${key}";
  in
  entry.mode == "0400"
  && entry.sopsFile == "fixture.yaml"
  && entry.restartUnits == [ "glance.service" ]
) full.secretNames;
pkgs.runCommand "glance-dashboard"
  {
    nativeBuildInputs = [
      full.package
      pkgs.jq
      pkgs.python3
      pkgs.prometheus.cli
    ];
  }
  ''
    export VM_HOSTS=${lib.escapeShellArg (builtins.toJSON (lib.genAttrs apiVMs endpoint))}
    export PROMETHEUS_URL="${prometheusRoot}/api/v1/query"
    # Run the stock calendar before any dashboard credentials exist.
    PATH=${staged.package}/bin:$PATH GLANCE_CSP=${lib.escapeShellArg staged.csp} \
      python3 ${./glance_test.py} ${pkgs.writeText "calendar.json" (builtins.toJSON staged.settings)}

    mkdir glance
    for key in ${lib.escapeShellArgs full.secretNames}; do
      echo "synthetic-$key" > "glance/$key"
    done
    glance secret:make > glance/secret_key
    glance password:hash synthetic > glance/password_hash
    echo 'Fixture, Test' > glance/weather_location
    ${render "base" base}
    ${render "full" full}
    ${render "prefixed" prefixed}
    ${validate "renamed" renamed}
    ${validate "host-disabled" hostDisabled}
    ${validate "local-only" localOnly}
    export GLANCE_CSP=${lib.escapeShellArg full.csp}
    # Exercise the full layout with a display name that differs from its route.
    NEWS_TITLE="Daily News" PRICE_AREA=${renamed.priceArea} python3 ${./glance_test.py} renamed.json
    export PROMETHEUS_URL="${prometheusRoot}/prometheus/api/v1/query"
    NEWS_TITLE="News" PRICE_AREA=${prefixed.priceArea} python3 ${./glance_test.py} prefixed.json
    jq '
      to_entries
      | map({record: ("glance_test_" + (.key|tostring)), expr: .value})
      | {groups: [{name: "glance", rules: .}]}
    ' queries.json > rules.yml
    promtool check rules --lint-fatal rules.yml
    touch "$out"
  ''
