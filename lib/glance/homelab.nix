{
  lib,
  page,
  bookmarks,
  link,
  grafana,
  monitor,
  monitoring,
  ...
}:
page
  {
    slug = "homelab";
    name = "Homelab";
  }
  [
    monitoring.host
    monitoring.storage
    monitoring.power
  ]
  [
    (monitor "Core services" [
      "pocket-id"
      "gitea"
      "searx"
      "immich"
      "jellyfin"
      "overseerr"
    ])
    (monitor "Media services" [
      "sonarr"
      "radarr"
      "prowlarr"
      "bazarr"
      "readarr"
      "sabnzbd"
      "qbittorrent"
    ])
  ]
  (
    lib.optional (grafana != null) (
      bookmarks "Grafana" [
        (link "Alert rules" "${grafana}/alerting/list")
        (link "Storage" monitoring.storage.title-url)
        (link "Power" monitoring.host.title-url)
        (link "UPS" monitoring.power.title-url)
        (link "Electricity" monitoring.electricity.title-url)
        (link "Media" monitoring.media.title-url)
      ]
    )
    ++ [ monitoring.electricity ]
  )
