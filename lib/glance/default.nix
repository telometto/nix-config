{
  lib,
  consts,
  canonicalDomain,
  jellyfinDomain,
  prometheusUrl,
  grafana,
  priceArea,
  instances,
  jellyfinSettings,
  glanceFiles,
  integrations ? [ ],
}:
let
  registry = import ../../vms/vm-registry.nix { inherit consts; };
  keys = {
    github = "github_token";
    gitea = "gitea_token";
    jellyfin = "jellyfin_api_key";
    seerr = "seerr_api_key";
    immich = "immich_api_key";
    sabnzbd = "sabnzbd_api_key";
    qbittorrent = "qbittorrent_api_key";
    sonarr = "sonarr_api_key";
    radarr = "radarr_api_key";
  };
  enabled = name: builtins.elem name integrations;
  secret = key: { _secret = glanceFiles.${key}; };
  localUrl =
    name:
    let
      vm = registry.${name};
    in
    "http://${vm.ip}:${toString vm.port}";
  serviceReady =
    name:
    (instances.${name}.enable or false) && (name != "jellyfin" || jellyfinSettings.vmServiceReady);
  publicUrl =
    name:
    let
      inherit (instances.${name}) publication;
    in
    if !serviceReady name then
      null
    else if name == "jellyfin" then
      if jellyfinSettings.vpsIPv4 != null then "https://jellyfin.${jellyfinDomain}" else null
    else if
      canonicalDomain != null && (publication.enable or false) && (publication.hostname or null) != null
    then
      "https://${publication.hostname}.${canonicalDomain}"
    else
      null;
  titleLink =
    name: path:
    let
      url = publicUrl name;
    in
    lib.optionalAttrs (url != null) { title-url = url + path; };
  labels = {
    searx = "SearXNG";
    jellyfin = "Jellyfin";
    overseerr = "Seerr";
    immich = "Immich";
    gitea = "Gitea";
    pocket-id = "Pocket ID";
    sonarr = "Sonarr";
    radarr = "Radarr";
    readarr = "Readarr";
    bazarr = "Bazarr";
    prowlarr = "Prowlarr";
    sabnzbd = "SABnzbd";
    qbittorrent = "qBittorrent";
  };
  link = title: url: { inherit title url; };
  service = name: (link labels.${name} (publicUrl name)) // { icon = "/assets/icons.svg#${name}"; };
  active = builtins.filter (name: publicUrl name != null);
  services = names: map service (active names);
  monitor = title: names: {
    inherit title;
    type = "monitor";
    cache = "1m";
    sites = map (
      name:
      service name
      // {
        # SearXNG's bot filter rejects Glance on the homepage but exempts /healthz.
        check-url = localUrl name + lib.optionalString (name == "searx") "/healthz";
      }
    ) (active names);
  };
  bookmarks = title: links: {
    inherit title;
    type = "bookmarks";
    groups = [ { inherit links; } ];
  };
  rss = title: urls: {
    inherit title;
    type = "rss";
    cache = "30m";
    limit = 10;
    collapse-after = 5;
    feeds = lib.mapAttrsToList (title: url: { inherit title url; }) urls;
  };
  markets = title: symbols: {
    inherit title;
    type = "markets";
    markets = lib.mapAttrsToList (name: symbol: { inherit name symbol; }) symbols;
  };
  releases = {
    type = "releases";
    cache = "6h";
    repositories = [
      "glanceapp/glance"
      "Jellyfin/jellyfin"
      "immich-app/immich"
      "seerr-team/seerr"
      "traefik/traefik"
      "grafana/grafana"
      "prometheus/prometheus"
    ];
  }
  // lib.optionalAttrs (enabled "github") { token = secret keys.github; };
  visibleWidgets = lib.concatMap (
    widget:
    if widget.type == "bookmarks" then
      let
        groups = builtins.filter (group: group.links != [ ]) widget.groups;
      in
      lib.optional (groups != [ ]) (widget // { inherit groups; })
    else
      lib.optional (widget.type != "monitor" || widget.sites != [ ]) widget
  );
  page =
    { slug, name }:
    left: center: right:
    let
      middle = visibleWidgets center;
      column = size: widgets: lib.optional (widgets != [ ]) { inherit size widgets; };
    in
    {
      inherit slug name;
      # Glance requires a full column. Expand the local metrics when guest cards disappear.
      columns =
        column (if middle == [ ] then "full" else "small") (visibleWidgets left)
        ++ column "full" middle
        ++ column "small" (visibleWidgets right);
    };
  monitoring = import ./monitoring.nix {
    inherit
      lib
      prometheusUrl
      grafana
      priceArea
      ;
  };
  common = {
    inherit
      lib
      page
      link
      bookmarks
      services
      monitor
      rss
      markets
      releases
      grafana
      serviceReady
      titleLink
      localUrl
      enabled
      monitoring
      ;
    token = name: secret keys.${name};
  };
in
{
  secretNames = [
    "secret_key"
    "password_hash"
    "weather_location"
  ]
  ++ map (name: keys.${name} or (throw "Unknown Glance integration: ${name}")) integrations;

  settings = {
    server.assets-path = "${./assets}";
    auth = {
      secret-key = secret "secret_key";
      users.admin.password-hash = secret "password_hash";
    };
    branding = {
      app-name = "Blizzard";
      logo-text = "BL";
    };
    theme = {
      background-color = "0 0 16";
      primary-color = "42 95 58";
      positive-color = "61 66 44";
      negative-color = "6 96 59";
      custom-css-file = "/assets/gruvbox.css";
      disable-picker = true;
    };
    pages = [
      (import ./home.nix (common // { location = secret "weather_location"; }))
      (import ./homelab.nix common)
      (import ./media.nix common)
      (import ./development.nix common)
      (import ./news.nix common)
      (import ./finance.nix common)
    ];
  };
}
