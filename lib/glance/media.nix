{
  lib,
  page,
  bookmarks,
  services,
  monitor,
  monitoring,
  enabled,
  token,
  localUrl,
  serviceReady,
  titleLink,
  ...
}:
let
  # Requests originate on Blizzard. Only the browser links use public routes.
  widget =
    name: title: path: request: body:
    let
      vm = if name == "seerr" then "overseerr" else name;
      clock = if name == "sonarr" then "now.UTC" else "now";
    in
    lib.optional (enabled name && serviceReady vm) (
      {
        type = "custom-api";
        inherit title;
        cache = "2m";
        options.key = token name;
        template = ''
          {{ $key := .Options.StringOr "key" "" }}
          ${lib.optionalString (path == calendarPath) "{{ $today := ${clock} }}"}
          {{ $res := newRequest "${localUrl vm}${path}" | ${request} | getResponse }}
          {{ if eq $res.Response.StatusCode 200 }}
          {{ with $res.JSON }}${body}{{ end }}
          {{ else }}Service unavailable{{ end }}
        '';
      }
      // titleLink vm ""
    );
  apiKey = ''withHeader "X-Api-Key" $key'';
  jellyfin = ''withHeader "Authorization" (printf "MediaBrowser Token=%q" $key)'';
  calendarPath = "/api/v3/calendar";
  calendar =
    format:
    ''${apiKey} | withParameter "start" ($today.Format "${format}") | withParameter "end" (($today.AddDate 0 0 7).Format "${format}")'';
  calendarList = rows: ''
    {{ $shown := 0 }}
    <ul class="list list-gap-4">
    ${rows}
    {{ if eq $shown 0 }}Nothing scheduled this week{{ end }}</ul>
  '';
  release = field: label: ''
    {{ if and (lt $shown 8) (eq $date (printf "%.10s" ($film.String "${field}"))) }}
      <li>{{ $film.String "title" }} <span class="color-primary">${label} · {{ $date }}</span></li>
      {{ $shown = add $shown 1 }}
    {{ end }}
  '';
in
page
  {
    slug = "media";
    name = "Media";
  }
  (
    [
      (bookmarks "Players & requests" (services [
        "jellyfin"
        "overseerr"
        "immich"
      ]))
      monitoring.media
    ]
    ++ widget "immich" "Immich library" "/api/server/statistics" apiKey ''
      {{ .Int "photos" }} photos · {{ .Int "videos" }} videos
    ''
  )
  (
    [
      (monitor "Library services" [
        "sonarr"
        "radarr"
        "readarr"
        "bazarr"
        "prowlarr"
      ])
    ]
    ++ widget "jellyfin" "Now playing" "/Sessions" jellyfin ''
      <ul>{{ range .Array "#(NowPlayingItem.Name)#" }}
      <li>{{ .String "NowPlayingItem.Name" }}</li>
      {{ else }}No active streams{{ end }}</ul>
    ''
    ++
      widget "jellyfin" "Recently added"
        "/Items?Recursive=true&IncludeItemTypes=Movie,Episode&SortBy=DateCreated&SortOrder=Descending&Limit=6"
        jellyfin
        ''
          <ul>{{ range .Array "Items" }}<li>{{ .String "Name" }}</li>{{ else }}No new titles{{ end }}</ul>
        ''
    ++ widget "seerr" "Requests" "/api/v1/request/count" apiKey ''
      <span class="color-primary">{{ .Int "pending" }}</span> pending · {{ .Int "total" }} total
    ''
    ++ widget "seerr" "Recent requests" "/api/v1/request?take=5&sort=added" apiKey ''
      <ul>{{ range .Array "results" }}
      <li>Request #{{ .Int "id" }} · {{ .String "type" }} · {{ printf "%.10s" (.String "createdAt") }}</li>
      {{ else }}No recent requests{{ end }}</ul>
    ''
    ++
      widget "sonarr" "Episodes this week" calendarPath
        ''${calendar "2006-01-02T00:00:00Z"} | withParameter "includeSeries" "true"''
        (calendarList ''
          {{ $start := printf "%.10s" ($res.Response.Request.URL.Query.Get "start") }}
          {{ $end := printf "%.10s" ($res.Response.Request.URL.Query.Get "end") }}
          {{ range $item := .Array "" }}
            {{ $date := printf "%.10s" ($item.String "airDateUtc") }}
            {{ if and (lt $shown 8) (ge $date $start) (lt $date $end) }}
              <li>{{ $item.String "series.title" }} <span class="color-primary">{{ $date }}</span></li>
              {{ $shown = add $shown 1 }}
            {{ end }}
          {{ end }}
        '')
    ++ widget "radarr" "Films this week" calendarPath (calendar "2006-01-02") (calendarList ''
      {{/* Radarr orders films by cinema date. Limit rows in release date order. */}}
      {{ $films := .Array "" }}
      {{ range $day := 7 }}
        {{ $date := ($today.AddDate 0 0 $day).Format "2006-01-02" }}
        {{ range $film := $films }}
          ${release "inCinemas" "Cinema"}
          ${release "digitalRelease" "Digital"}
          ${release "physicalRelease" "Physical"}
        {{ end }}
      {{ end }}
    '')
  )
  (
    [
      (bookmarks "Downloads" (services [
        "qbittorrent"
        "sabnzbd"
      ]))
    ]
    ++
      widget "qbittorrent" "Active downloads"
        "/api/v2/torrents/info?filter=downloading&sort=dlspeed&reverse=true&limit=5"
        ''withHeader "Authorization" (printf "Bearer %s" $key)''
        ''
          {{ $shown := 0 }}
          <ul>{{ range .Array "" }}
            {{ $speed := .Int "dlspeed" }}
            {{ if gt $speed 0 }}
              {{ $progress := .Float "progress" }}
              {{ $percent := toInt (mul 100.0 $progress) }}
              {{/* Multiplication can put an exact percentage just below its boundary. */}}
              {{ $next := add $percent 1 }}
              {{ if ge $progress (div $next 100.0) }}{{ $percent = $next }}{{ end }}
              <li class="text-truncate">{{ .String "name" }}</li>
              <li class="color-primary">{{ $percent }}% · {{ if lt $speed 1024 }}{{ $speed }} B/s{{ else }}{{ div $speed 1024 }} KiB/s{{ end }}</li>
              {{ $shown = add $shown 1 }}
            {{ end }}
          {{ end }}
          {{ if eq $shown 0 }}No active downloads{{ end }}</ul>
        ''
    ++
      widget "sabnzbd" "SABnzbd queue" "/api"
        ''withHeader "Content-Type" "application/x-www-form-urlencoded" | withStringBody (printf "mode=queue&output=json&limit=5&apikey=%s" (urlquery $key))''
        ''
          {{ if .String "error" }}Queue unavailable{{ else }}
          {{ .String "queue.noofslots" }} jobs · {{ .String "queue.kbpersec" }} KiB/s
          <ul>{{ range .Array "queue.slots" }}
          <li class="text-truncate">{{ .String "percentage" }}% · {{ .String "filename" }}</li>
          {{ end }}</ul>{{ end }}
        ''
  )
