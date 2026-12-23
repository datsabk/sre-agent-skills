#!/usr/bin/env bash
# update-components.sh [VERSION] - regenerate
# skills/otel-collector-debugging/scripts/otelcol_components.jq, the component
# support table used by otelcol-lint.sh, from upstream metadata.yaml files.
#
# Maintainer tool (not run by tests or CI). Needs gh (authenticated), mikefarah
# yq v4 and jq. VERSION defaults to the latest opentelemetry-collector-releases
# tag. Every component listed in the otelcol-contrib distribution manifest is
# read from opentelemetry-collector or opentelemetry-collector-contrib at that
# tag: its type, deprecated alias, class and per-signal stability.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT="$ROOT/skills/otel-collector-debugging/scripts/otelcol_components.jq"
for tool in gh yq jq; do
  command -v "$tool" >/dev/null 2>&1 || {
    echo "update-components: $tool is required" >&2
    exit 2
  }
done

VERSION="${1:-$(gh api repos/open-telemetry/opentelemetry-collector-releases/releases/latest --jq .tag_name)}"
case "$VERSION" in v*) ;; *) VERSION="v$VERSION" ;; esac
WORK=$(mktemp -d "${TMPDIR:-/tmp}/otelcol-components.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

raw() { gh api -H "Accept: application/vnd.github.raw" "repos/$1/contents/$2?ref=$3"; }

raw open-telemetry/opentelemetry-collector-releases distributions/otelcol-contrib/manifest.yaml "$VERSION" >"$WORK/manifest.yaml"
CORE="go.opentelemetry.io/collector/"
CONTRIB="github.com/open-telemetry/opentelemetry-collector-contrib/"
: >"$WORK/meta.jsonl"
yq -r '[.extensions, .receivers, .processors, .exporters, .connectors] | .[] | .[] | .gomod' "$WORK/manifest.yaml" |
  awk '{print $1}' >"$WORK/modules.txt"
while read -r mod; do
  case "$mod" in
    "$CORE"*)
      repo=open-telemetry/opentelemetry-collector
      path=${mod#"$CORE"}
      ;;
    "$CONTRIB"*)
      repo=open-telemetry/opentelemetry-collector-contrib
      path=${mod#"$CONTRIB"}
      ;;
    *)
      echo "skipped (not in core or contrib): $mod" >&2
      continue
      ;;
  esac
  if ! raw "$repo" "$path/metadata.yaml" "$VERSION" >"$WORK/m.yaml" 2>/dev/null; then
    echo "skipped (no metadata.yaml): $path" >&2
    continue
  fi
  yq -o=json -I=0 '{"type": .type, "alias": .deprecated_type, "class": .status.class,
    "stability": (.status.stability // {}), "deprecation": (.status.deprecation // {})}' "$WORK/m.yaml" >>"$WORK/meta.jsonl"
done <"$WORK/modules.txt"

# Components removed upstream, with the release that removed them and the
# replacement (from the core and contrib CHANGELOG.md files).
cat >"$WORK/removed.json" <<'JSON'
{
  "exporter": {
    "logging": {"removed": "v0.111.0", "replacement": "the `debug` exporter (logging was deprecated in v0.86.0)"},
    "jaeger": {"removed": "v0.86.0", "replacement": "`otlp_grpc` (`otlp`): Jaeger accepts OTLP natively"},
    "jaeger_thrift": {"removed": "v0.86.0", "replacement": "`otlp_grpc` or `otlp_http`: Jaeger accepts OTLP natively"},
    "loki": {"removed": "v0.131.0", "replacement": "`otlp_http` (`otlphttp`) to Loki's native OTLP endpoint"},
    "opencensus": {"removed": "v0.134.0", "replacement": "`otlp_grpc` (`otlp`)"},
    "sapm": {"removed": "v0.148.0", "replacement": "`otlp_http` (`otlphttp`)"},
    "stackdriver": {"removed": "v0.50.0", "replacement": "`googlecloud`"}
  },
  "receiver": {
    "opencensus": {"removed": "v0.134.0", "replacement": "`otlp`"},
    "sapm": {"removed": "v0.135.0", "replacement": "`otlp`"},
    "signalfx": {"removed": "v0.165.0", "replacement": "`otlp`"},
    "wavefront": {"removed": "v0.162.0", "replacement": "none upstream"}
  },
  "processor": {
    "spanmetrics": {"removed": "v0.96.0", "replacement": "the `span_metrics` (`spanmetrics`) connector"},
    "servicegraph": {"removed": "v0.94.0", "replacement": "the `service_graph` (`servicegraph`) connector"},
    "datadog": {"removed": "v0.94.0", "replacement": "the `datadog` connector"},
    "routing": {"removed": "v0.133.0", "replacement": "the `routing` connector"}
  },
  "extension": {
    "memory_ballast": {"removed": "v0.109.0", "replacement": "the `GOMEMLIMIT` environment variable plus the `memory_limiter` processor"}
  },
  "connector": {}
}
JSON

jq -rs --arg version "$VERSION" --slurpfile removed "$WORK/removed.json" '
  . as $all
  | def signals: [.stability | to_entries[] | .value[]] | unique;
  def by_class($c): $all | map(select(.class == $c)) | sort_by(.type);
  def table($c): by_class($c) | map({key: .type, value: signals}) | from_entries;
  def aliases($c): by_class($c) | map(select(.alias != null) | {key: .alias, value: .type}) | from_entries;
  def deprecated($c): by_class($c)
    | map(select((.stability.deprecated // .stability.unmaintained // null) != null)
          | {key: .type, value: {
              status: (if .stability.deprecated then "deprecated" else "unmaintained" end),
              signals: (.stability.deprecated // .stability.unmaintained),
              date: ([.deprecation[]?.date // empty] | first // ""),
              migration: ([.deprecation[]?.migration // empty] | first // "")}})
    | from_entries;
  ["receiver", "processor", "exporter", "connector", "extension"] as $classes
  | "# otelcol_components.jq - component support table for otelcol-lint.sh.",
    "# GENERATED by tests/otel-collector-debugging/update-components.sh from the",
    "# metadata.yaml of every component in the otelcol-contrib \($version) distribution",
    "# (opentelemetry-collector and opentelemetry-collector-contrib). Do not edit by hand.",
    "",
    "def otelcol_table_version: \($version | tojson);",
    "",
    "# class -> type -> signals the component supports (any stability level).",
    "def otelcol_components: {",
    ([$classes[] as $c | "  \($c | tojson): \(table($c) | tojson)"] | join(",\n")),
    "};",
    "",
    "# class -> deprecated alias -> current type.",
    "def otelcol_aliases: \([$classes[] | {key: ., value: aliases(.)}] | from_entries | tojson);",
    "",
    "# class -> type -> deprecation or unmaintained status from metadata.yaml.",
    "def otelcol_deprecated: \([$classes[] | {key: ., value: deprecated(.)}] | from_entries | tojson);",
    "",
    "# class -> type -> {removed, replacement} for components removed upstream.",
    "def otelcol_removed: \($removed[0] | tojson);"
' "$WORK/meta.jsonl" >"$OUT"
echo "wrote $OUT ($(wc -l <"$WORK/meta.jsonl" | tr -d ' ') components, $VERSION)"
