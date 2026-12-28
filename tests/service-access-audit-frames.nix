{ pkgs }:
let
  datasourceVersion = pkgs.grafanaPlugins.victoriametrics-logs-datasource.version;
  # Fetch only the consumed files. Both releases have identical extractFields.ts.
  grafanaRevisions = {
    "13.3.3" = "be3ef9bf2478a57554780558bf5100fa0a4854c5";
    "13.3.4" = "e0196caa3523763c2951049ad9ee5fe74c2bae7e";
  };
  pluginRoot = "https://raw.githubusercontent.com/VictoriaMetrics/victorialogs-datasource/a5450dee43595fd480c52dd362ced1d7430ab36b";
  grafanaRoot = "https://raw.githubusercontent.com/grafana/grafana/${
    grafanaRevisions.${pkgs.grafana.version}
  }";
  plugin =
    path: hash:
    pkgs.fetchurl {
      url = "${pluginRoot}/${path}";
      inherit hash;
    };
  sources = {
    "frameUtils.ts" =
      plugin "src/transformers/utils/frame/frameUtils.ts" "sha256-VE4ZHEHz4CYqlGf1QtlyeQJD7+wpvpZDBvvTzmKnzqI=";
    "labelField.ts" =
      plugin "src/transformers/fields/labelField.ts" "sha256-GkgRI4JSlXygVCkFf17V9Sj0+Jh1ctCapMh+3Swz0Dg=";
    "levelField.ts" =
      plugin "src/transformers/fields/levelField.ts" "sha256-k/V9dRgxYYMVRuraJISy1J3YhAh7NrwNnWuIiI4xxWs=";
    "streamFrameProcessor.ts" =
      plugin "src/transformers/frameProcessors/streamFrameProcessor.ts" "sha256-rJfuuKG4MYjYxdvySrkHtcpNKaiFk9CuO3qnxyx2Zlw=";
    "transformBackendResult.ts" =
      plugin "src/transformers/transformBackendResult.ts" "sha256-U8wGPYXS8zwsw8yFVJkcQr19zCIjxSqphl25I95BCUg=";
    "transformer-types.ts" =
      plugin "src/transformers/types.ts" "sha256-cJH7jvWXQlik7gAl5lOomKBOZcpVV+FW8iTacmgp5T0=";
    "datasource.go" =
      plugin "pkg/plugin/datasource.go" "sha256-sKGcjqdFiPyz/AXxaRdVvuYVPzi49aaEi7D2TscL7Cc=";
    "response.go" =
      plugin "pkg/plugin/response.go" "sha256-4StMqNRjM25c3fqClMC4rkqAz+Sbv/mY172vbzipFRA=";
    "response_logs.go" =
      plugin "pkg/plugin/response_logs.go" "sha256-TbYD/glDQ2OdVM7xV59TXQWojYSpmY11CRwpytYv7SY=";
    "log_reader.go" =
      plugin "pkg/plugin/log_reader.go" "sha256-ws/v3N4JvRz47Hc5jzV4KWMt6V1tCoQHMF6EkuoU2v8=";
    "grafana-extract.ts" = pkgs.fetchurl {
      url = "${grafanaRoot}/public/app/features/transformers/extractFields/extractFields.ts";
      hash = "sha256-Eh0szWESLqw2srwjIDGznIO9em5j8kmGSgvLaylV2FY=";
    };
  };
in
assert pkgs.lib.assertMsg (
  grafanaRevisions ? ${pkgs.grafana.version}
) "Update service-access frame fixture sources for Grafana ${pkgs.grafana.version}";
assert pkgs.lib.assertMsg (
  datasourceVersion == "0.34.0"
) "Update service-access frame fixture sources for datasource ${datasourceVersion}";
pkgs.linkFarm "service-access-frame-sources" (
  pkgs.lib.mapAttrsToList (name: path: { inherit name path; }) sources
)
