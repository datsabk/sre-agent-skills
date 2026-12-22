#!/usr/bin/env bash
# cardinality-audit.sh - read-only audit of Prometheus series cardinality:
# top metrics and labels, unbounded label values, histogram bucket explosion,
# series churn and jobs that dominate ingestion. Part of sre-agent-skills
# (Apache-2.0); see ../SKILL.md.
# shellcheck disable=SC2016 # jq programs are single-quoted on purpose
set -euo pipefail
RO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RO_TOOL="cardinality-audit"
# shellcheck source=_ro.sh
. "$RO_DIR/_ro.sh"

usage() {
  cat <<'EOF'
Usage: cardinality-audit.sh --url URL [options]

Finds which metrics and labels blow up a Prometheus server: series by metric,
labels with many values and ID-like value shapes, histogram bucket explosion,
series churn and jobs that dominate ingestion. Read-only: HTTP GET only.

Options:
      --url URL                Prometheus base URL, e.g. http://localhost:9090
                               (required unless --from-dir)
      --bearer-token-file F    Send the token in F as a bearer token
      --top N                  Entries per statistic from /api/v1/status/tsdb
                               (default 20, max 10000)
      --metric NAME            Also break down one metric by label
      --json                   Print the machine-readable report
      --from-dir DIR           Analyze a saved capture instead of the live server
      --save-dir DIR           Also save sanitized captures to DIR (for bug reports)
  -h, --help                   Show this help

Exit codes: 0 no problems, 1 problems found, 2 usage or access error,
3 refused by the read-only guard.
EOF
}

ro_parse_common "$@"
URL=""
TOP=20
METRIC=""
TOKEN_FILE=""
set -- ${RO_REST[@]+"${RO_REST[@]}"}
while [ $# -gt 0 ]; do
  case "$1" in
    --url | --bearer-token-file | --top | --metric)
      if [ $# -lt 2 ] || [ -z "$2" ]; then ro_usage_error "$1 requires a value"; fi
      case "$1" in
        --url) URL="$2" ;;
        --bearer-token-file) TOKEN_FILE="$2" ;;
        --top) TOP="$2" ;;
        --metric) METRIC="$2" ;;
      esac
      shift 2
      ;;
    --url=*)
      URL="${1#*=}"
      shift
      ;;
    --bearer-token-file=*)
      TOKEN_FILE="${1#*=}"
      shift
      ;;
    --top=*)
      TOP="${1#*=}"
      shift
      ;;
    --metric=*)
      METRIC="${1#*=}"
      shift
      ;;
    -*) ro_usage_error "unknown option: $1" ;;
    *) ro_usage_error "unexpected argument: $1" ;;
  esac
done
if [ -n "$RO_NS" ] || [ "$RO_ALL_NS" = 1 ] || [ -n "$RO_CONTEXT" ]; then
  ro_usage_error "-n, -A and --context do not apply; pass --url"
fi
case "$TOP" in
  '' | *[!0-9]* | 0) ro_usage_error "--top must be a positive integer" ;;
esac
if [ "$TOP" -gt 10000 ]; then ro_usage_error "--top must not exceed 10000 (the /api/v1/status/tsdb maximum)"; fi
if [ -z "$RO_FROM_DIR" ]; then
  [ -n "$URL" ] || ro_usage_error "--url is required"
  case "$URL" in
    http://* | https://*) ;;
    *) ro_usage_error "--url must start with http:// or https://" ;;
  esac
  case "$URL" in
    *://*@*) ro_usage_error "do not put credentials in --url; use --bearer-token-file" ;;
  esac
fi
URL="${URL%/}"
if [ -n "$TOKEN_FILE" ]; then
  [ -r "$TOKEN_FILE" ] || ro_usage_error "cannot read --bearer-token-file: $TOKEN_FILE"
  RO_BEARER_TOKEN_FILE="$TOKEN_FILE"
fi

RO_NEEDS_KUBECTL=0
ro_init
if [ -z "$RO_FROM_DIR" ]; then ro_require curl "https://curl.se"; fi
if [ -n "$URL" ]; then RO_SCOPE="Prometheus $URL"; else RO_SCOPE="Prometheus API (saved capture)"; fi
API="$URL/api/v1"

# Options for the analysis (always taken from the command line, also in replay).
jq -n --argjson top "$TOP" --arg metric "$METRIC" \
  '{top: $top, metric: (if $metric == "" then null else $metric end)}' >"$RO_WORK/options.json"

# --- helpers local to this skill ---------------------------------------------

q() { printf '%s/query?query=%s' "$API" "$(ro_urlencode "$1")"; }

# keyed_init NAME: a capture that maps keys (label or metric names) to API
# responses. Replay copies the saved map; live mode starts empty.
keyed_init() {
  local out="$RO_WORK/$1.json"
  if [ -n "$RO_FROM_DIR" ] && [ -f "$RO_FROM_DIR/$1.json" ]; then
    cp "$RO_FROM_DIR/$1.json" "$out"
  else
    echo '{}' >"$out"
  fi
}

# collect_http_keyed NAME KEY URL: optional GET (live mode only) stored as
# NAME.json[KEY]; a failure stores null and records a data gap.
collect_http_keyed() {
  local name="$1" key="$2" url="$3" out="$RO_WORK/$1.json"
  [ -z "$RO_FROM_DIR" ] || return 0
  if http_get "$url" >"$RO_WORK/.kbody" 2>"$RO_WORK/.kerr" &&
    jq --arg k "$key" --slurpfile v "$RO_WORK/.kbody" '. + {($k): $v[0]}' "$out" >"$RO_WORK/.ktmp" 2>>"$RO_WORK/.kerr"; then
    mv "$RO_WORK/.ktmp" "$out"
  else
    jq --arg k "$key" '. + {($k): null}' "$out" >"$RO_WORK/.ktmp" && mv "$RO_WORK/.ktmp" "$out"
    _ro_gap "${name}[$key]: GET ${url#"$URL"} failed: $(tr '\n' ' ' <"$RO_WORK/.kerr" | cut -c1-200)"
  fi
}

# jqw FILTER [ARGS...] -> run a jq helper over the captures (live decisions only).
jqw() {
  local f="$1"
  shift
  jq -r -L "$RO_DIR" "$@" "include \"cardinality\"; $f" "$RO_WORK/tsdb.json"
}

# --- captures -----------------------------------------------------------------

# The churn query doubles as the reachability check: every Prometheus-compatible
# API serves /api/v1/query.
collect_http churn "$(q 'rate(prometheus_tsdb_head_series_created_total[1h])')"
collect_http_opt buildinfo "$API/status/buildinfo"
collect_http_opt runtimeinfo "$API/status/runtimeinfo"
# limit: Prometheus >= 2.45 (ignored before); topN: VictoriaMetrics.
collect_http_opt tsdb "$API/status/tsdb?limit=$TOP&topN=$TOP"
collect_http_opt scrape_jobs "$(q 'topk(20, sum by (job) (scrape_samples_post_metric_relabeling))')"
collect_http_opt scrape_max "$(q 'topk(20, max by (job) (scrape_samples_post_metric_relabeling))')"
collect_http_opt scrape_total "$(q 'sum(scrape_samples_post_metric_relabeling)')"
collect_http_opt churn_jobs "$(q 'topk(10, sum by (job) (sum_over_time(scrape_series_added[1h])))')"
collect_http_opt rules "$API/rules?exclude_alerts=true"

# The series and label-values APIs honor `limit` from Prometheus 2.51; older
# servers (and servers that report another version) would return everything,
# so without it only labels whose value count is already known to be small are
# sampled and no series samples are taken.
LIMIT_OK=$(jq -r -L "$RO_DIR" 'include "cardinality"; if limit_supported then "yes" else "no" end' "$RO_WORK/buildinfo.json")

keyed_init label_values
keyed_init label_series
keyed_init metric_series
if [ -z "$RO_FROM_DIR" ]; then
  while IFS="$(printf '\t')" read -r label path; do
    [ -n "$label" ] || continue
    collect_http_keyed label_values "$label" "$API/label/$path/values?limit=200"
  done < <(jqw 'sample_label_candidates($ok) | "\(.)\t\(label_path_name | @uri)"' --arg ok "$LIMIT_OK")
  if [ "$LIMIT_OK" = yes ]; then
    while IFS="$(printf '\t')" read -r label match; do
      [ -n "$label" ] || continue
      collect_http_keyed label_series "$label" "$API/series?$match&limit=30"
    done < <(jq -r -L "$RO_DIR" 'include "cardinality"; to_entries[] | select(.value != null)
      | (.value | prom_data // [] | .[0:3]) as $vals | select(($vals | length) > 0)
      | "\(.key)\t\([$vals[] as $v | "match[]=" + ("{\(.key | selector_label)=\($v | tojson)}" | @uri)] | join("&"))"' \
      "$RO_WORK/label_values.json")
    while IFS="$(printf '\t')" read -r metric match; do
      [ -n "$metric" ] || continue
      collect_http_keyed metric_series "$metric" "$API/series?match[]=$match&limit=20"
    done < <(jqw 'sample_metric_candidates | "\(.)\t\("{__name__=\(tojson)}" | @uri)"')
  fi
fi
BUCKET_SEL=$(jqw 'bucket_count_selector')
if [ -n "$BUCKET_SEL" ]; then
  collect_http_opt histogram_counts "$(q "count by (__name__) ($BUCKET_SEL)")"
fi
ro_default histogram_counts null

# --metric: per-label breakdown of one metric.
keyed_init focus_values
if [ -n "$METRIC" ]; then
  SEL=$(jq -rn --arg m "$METRIC" '"{__name__=\($m | tojson)}"')
  collect_http_opt focus_count "$(q "count($SEL)")"
  collect_http_opt focus_labels "$API/labels?match[]=$(ro_urlencode "$SEL")"
  if [ "$LIMIT_OK" = yes ]; then
    collect_http_opt focus_series "$API/series?match[]=$(ro_urlencode "$SEL")&limit=500"
  fi
  if [ -z "$RO_FROM_DIR" ]; then
    while IFS="$(printf '\t')" read -r label path; do
      [ -n "$label" ] || continue
      collect_http_keyed focus_values "$label" "$API/label/$path/values?match[]=$(ro_urlencode "$SEL")&limit=1000"
    done < <(jq -r -L "$RO_DIR" --arg ok "$LIMIT_OK" --slurpfile count "$RO_WORK/focus_count.json" \
      'include "cardinality"; focus_label_candidates($ok; $count[0]) | "\(.)\t\(label_path_name | @uri)"' "$RO_WORK/focus_labels.json")
  fi
fi
ro_default focus_count null
ro_default focus_labels null
ro_default focus_series null

ro_report "$RO_DIR/cardinality-report.jq"
