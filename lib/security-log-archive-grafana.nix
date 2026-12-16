let
  grafanaAlerts = import ./grafana-alerts.nix;
in
spec: {
  inherit (spec) uid title;
  condition = "B";
  for = spec.hold;
  noDataState = "OK";
  execErrState = "Error";
  isPaused = false;
  labels = {
    service = "security-log-archive";
    inherit (spec) severity;
  };
  annotations = {
    summary = spec.title;
    inherit (spec) description;
  };
  data = [
    (grafanaAlerts.prometheusQuery { expr = "count(${spec.expr}) or vector(0)"; })
    grafanaAlerts.threshold
  ];
}
