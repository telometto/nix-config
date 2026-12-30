{
  lib,
  page,
  location,
  bookmarks,
  link,
  services,
  monitor,
  monitoring,
  grafana,
  rss,
  markets,
  releases,
  ...
}:
page
  {
    slug = "home";
    name = "Home";
  }
  [
    {
      type = "clock";
      hour-format = "24h";
      timezones = [
        {
          timezone = "Europe/Oslo";
          label = "Oslo";
        }
      ];
    }
    {
      type = "calendar";
      first-day-of-week = "monday";
    }
    (bookmarks "Quick links" (
      lib.optional (grafana != null) (link "Grafana" grafana)
      ++ [
        (link "GitHub" "https://github.com/")
        (link "NixOS packages" "https://search.nixos.org/packages")
        (link "Cloudflare" "https://dash.cloudflare.com/")
      ]
    ))
  ]
  [
    {
      type = "bookmarks";
      title = "Favourites";
      groups = [
        {
          links = services [
            "jellyfin"
            "overseerr"
            "immich"
          ];
        }
        {
          links = services [
            "gitea"
            "pocket-id"
            "searx"
          ];
        }
      ];
    }
    (monitor "Service status" [
      "jellyfin"
      "overseerr"
      "immich"
      "searx"
      "gitea"
      "pocket-id"
    ])
    (rss "Headlines" {
      NRK = "https://www.nrk.no/toppsaker.rss";
      BBC = "https://feeds.bbci.co.uk/news/world/rss.xml";
      "Ars Technica" = "https://feeds.arstechnica.com/arstechnica/index";
    })
  ]
  [
    {
      type = "weather";
      inherit location;
      hide-location = true;
      units = "metric";
      hour-format = "24h";
    }
    monitoring.electricity
    (markets "At a glance" {
      "USD/NOK" = "NOK=X";
      "EUR/NOK" = "EURNOK=X";
      "Oslo Børs" = "OSEBX.OL";
    })
    (releases // { limit = 4; })
  ]
