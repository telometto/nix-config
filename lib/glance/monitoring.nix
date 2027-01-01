{
  lib,
  prometheusUrl,
  grafana,
  priceArea,
}:
let
  # One instant query per card. Tag each single-value expression so missing
  # samples cannot shift the labels on the remaining rows.
  card =
    title: uid: rows:
    let
      query = lib.concatMapStringsSep " or " (
        row: ''label_replace((${row.expr}), "row", "${row.id}", "", ".*")''
      ) rows;
    in
    {
      type = "custom-api";
      inherit title;
      cache = "1m";
      # A failed top-level request leaves the previous HTML in Glance's cache.
      # Fetch inside the template so even a non-JSON error replaces old readings.
      options = {
        url = "${prometheusUrl}/api/v1/query";
        inherit query;
      };
      template = ''
        {{ $res := newRequest (.Options.StringOr "url" "") | withParameter "query" (.Options.StringOr "query" "") | getResponse }}
        {{ if and (eq $res.Response.StatusCode 200) (eq ($res.JSON.String "status") "success") }}
        <dl class="readings">
        ${lib.concatMapStringsSep "\n" (row: ''
          <dt>${row.label}</dt><dd>
          {{ with $res.JSON.String "data.result.#(metric.row==\"${row.id}\").value.1" }}
            {{ if eq . "NaN" }}—{{ else }}{{ . }}${row.unit}{{ end }}
          {{ else }}—{{ end }}</dd>
        '') rows}
        </dl>
        {{ else }}Metrics unavailable{{ end }}
      '';
    }
    // lib.optionalAttrs (grafana != null) { title-url = "${grafana}/d/${uid}"; };
  metric = id: label: unit: expr: {
    inherit
      id
      label
      unit
      expr
      ;
  };
  arr =
    id: label: series:
    metric id label "" ''sum(${series}{job="arr-exporter"})'';
  # Exportarr omits empty queues. Only infer zero for a successful scrape.
  queue =
    id: label: service:
    metric id label ""
      ''sum(${service}_queue_total{job="arr-exporter"}) or 0 * max(up{job="arr-exporter",arr_service="${service}"} == 1)'';
in
{
  electricity = card "${priceArea} · NOK/kWh" "electricity-prices" [
    (metric "spot" "Spot incl. VAT" ""
      ''round(max(electricity_spot_price_nok_per_kwh{area="${priceArea}",tax="incl_mva"}), 0.001)''
    )
    (metric "total" "Total" ""
      ''round(max(electricity_total_cost_nok_per_kwh{area="${priceArea}",tax="incl_mva"}), 0.001)''
    )
  ];
  host = card "Blizzard" "power-consumption" [
    (metric "cpu" "CPU" "%"
      ''round(100 - avg(rate(node_cpu_seconds_total{job="node",mode="idle"}[5m])) * 100)''
    )
    (metric "ram" "Memory" "%"
      "round(100 - 100 * sum(node_memory_MemAvailable_bytes) / sum(node_memory_MemTotal_bytes))"
    )
    (metric "temperature" "Hottest sensor" " °C" "round(max(node_hwmon_temp_celsius))")
    (metric "uptime" "Uptime" " d" "round((time() - max(node_boot_time_seconds)) / 86400, 0.1)")
    (metric "power" "CPU package" " W" "round(sum(rate(node_rapl_package_joules_total[5m])), 0.1)")
    (metric "vms" "Active VMs" ""
      ''sum(node_systemd_unit_state{name=~"microvm@.+[.]service",state="active"})''
    )
  ];
  storage = card "ZFS" "zfs-overview" [
    (metric "pools" "Pools" "" "count(zfs_pool_health)")
    (metric "issues" "Non-online" "" "sum(zfs_pool_health != bool 0)")
    (metric "used" "Allocated" " TiB" "round(sum(zfs_pool_allocated_bytes) / 1024^4, 0.1)")
    (metric "free" "Free" " TiB" "round(sum(zfs_pool_free_bytes) / 1024^4, 0.1)")
  ];
  power = card "Eaton UPS" "ups-nut-monitoring" [
    (metric "battery" "Battery" "%" "min(network_ups_tools_battery_charge)")
    (metric "runtime" "Runtime" " min" "round(min(network_ups_tools_battery_runtime) / 60)")
    (metric "load" "Load" "%" "max(network_ups_tools_ups_load)")
    (metric "watts" "Draw" " W" "max(network_ups_tools_ups_realpower)")
  ];
  media = card "Library & queues" "arr-services" [
    (queue "tv" "TV queue" "sonarr")
    (arr "episodes" "Missing episodes" "sonarr_episode_missing_total")
    (queue "movies" "Film queue" "radarr")
    (arr "missing" "Missing films" "radarr_movie_missing_total")
    (arr "books" "Books" "readarr_book_total")
    (arr "wanted" "Missing books" "readarr_book_missing_total")
    (arr "subs" "TV missing subs" "bazarr_episode_subtitles_missing_total")
    (arr "filmsubs" "Films missing subs" "bazarr_movie_subtitles_missing_total")
    (arr "indexers" "Enabled indexers" "prowlarr_indexer_enabled_total")
    (metric "latency" "Indexer latency" " ms" "round(avg(prowlarr_indexer_average_response_time_ms))")
  ];
}
