{ page, rss, ... }:
page
  {
    slug = "news";
    name = "News";
  }
  [
    (rss "Norway" {
      NRK = "https://www.nrk.no/toppsaker.rss";
      "Teknisk Ukeblad" = "https://www.tu.no/rss";
      Digi = "https://www.digi.no/rss";
    })
    (rss "World" {
      BBC = "https://feeds.bbci.co.uk/news/world/rss.xml";
      "The Guardian" = "https://www.theguardian.com/world/rss";
    })
  ]
  [
    (rss "Technology" {
      "Ars Technica" = "https://feeds.arstechnica.com/arstechnica/index";
      "The Verge" = "https://www.theverge.com/rss/index.xml";
    })
    {
      type = "hacker-news";
      limit = 12;
      collapse-after = 6;
    }
    (rss "Linux & Nix" {
      LWN = "https://lwn.net/headlines/rss";
      Phoronix = "https://www.phoronix.com/rss.php";
      "NixOS Discourse" = "https://discourse.nixos.org/latest.rss";
      NixOS = "https://nixos.org/blog/announcements-rss.xml";
    })
  ]
  [
    (rss "Security" {
      KrebsOnSecurity = "https://krebsonsecurity.com/feed/";
      BleepingComputer = "https://www.bleepingcomputer.com/feed/";
    })
    (rss "Self-hosting" { "selfh.st" = "https://selfh.st/rss/"; })
    {
      type = "group";
      widgets =
        map
          (subreddit: {
            type = "reddit";
            inherit subreddit;
            limit = 6;
          })
          [
            "selfhosted"
            "homelab"
          ];
    }
  ]
