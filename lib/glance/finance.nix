{
  page,
  markets,
  rss,
  monitoring,
  ...
}:
page
  {
    slug = "finance";
    name = "Finance";
  }
  [
    (markets "Currencies" {
      "USD/NOK" = "NOK=X";
      "EUR/NOK" = "EURNOK=X";
      "GBP/NOK" = "GBPNOK=X";
      "EUR/USD" = "EURUSD=X";
    })
    monitoring.electricity
  ]
  [
    (markets "Indices" {
      "Oslo Børs" = "OSEBX.OL";
      "S&P 500" = "^GSPC";
      Nasdaq = "^IXIC";
      DAX = "^GDAXI";
      "FTSE 100" = "^FTSE";
      "Euro Stoxx 50" = "^STOXX50E";
    })
    (rss "Business" {
      E24 = "https://e24.no/rss";
      BBC = "https://feeds.bbci.co.uk/news/business/rss.xml";
      "The Guardian" = "https://www.theguardian.com/business/rss";
    })
  ]
  [
    (markets "Commodities" {
      "Brent crude" = "BZ=F";
      Gold = "GC=F";
    })
    (markets "Crypto" {
      Bitcoin = "BTC-USD";
      Ethereum = "ETH-USD";
    })
  ]
