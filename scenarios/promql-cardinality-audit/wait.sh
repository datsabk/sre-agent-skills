#!/usr/bin/env bash
# wait.sh - block until the promql-cardinality-audit compose stack (Prometheus +
# avalanche on localhost:9090) has ingested the synthetic series and its own
# head-series metrics, so the audit has data for every check.
set -euo pipefail
PROM="${PROM_URL:-http://localhost:9090}"

# prom_true QUERY -> success when the instant query returns at least one sample.
prom_true() {
  curl -fsS --max-time 10 -G "$PROM/api/v1/query" --data-urlencode "query=$1" 2>/dev/null |
    jq -e '.data.result | length > 0' >/dev/null 2>&1
}

wait_for_query() {
  local query="$1" timeout="${2:-240}" waited=0
  while [ "$waited" -lt "$timeout" ]; do
    if prom_true "$query"; then return 0; fi
    sleep 5
    waited=$((waited + 5))
  done
  echo "timed out after ${timeout}s waiting for: $query" >&2
  return 1
}

wait_for_query 'count({job="avalanche"}) > 10000'
wait_for_query 'rate(prometheus_tsdb_head_series_created_total[1h]) > 0'
wait_for_query 'sum(scrape_samples_post_metric_relabeling{job="avalanche"}) > 10000'
# Churn is only reported once avalanche rotated its series (--series-interval=60):
# the head then still holds the previous generation, which is no longer scraped.
wait_for_query 'max(prometheus_tsdb_head_series) > 1.25 * sum(scrape_samples_post_metric_relabeling)'
