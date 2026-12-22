#!/usr/bin/env bash
# wait.sh - block until the otel-collector-debugging compose scenario is in its
# failure state: the collector's internal metrics report send_failed or
# enqueue_failed above zero for its exporter.
set -euo pipefail
url="${OTELCOL_METRICS_URL:-http://localhost:8888/metrics}"
timeout="${1:-240}"
waited=0
while [ "$waited" -lt "$timeout" ]; do
  if curl -fsS --max-time 5 "$url" 2>/dev/null |
    awk '/^otelcol_exporter_(send_failed|enqueue_failed)_[a-z_]+(\{| )/ && $NF + 0 > 0 { found = 1 } END { exit !found }'; then
    exit 0
  fi
  sleep 5
  waited=$((waited + 5))
done
echo "timed out after ${timeout}s waiting for send_failed or enqueue_failed > 0 at $url" >&2
curl -fsS --max-time 5 "$url" 2>&1 | grep -E '^otelcol_(exporter|receiver)_' >&2 || true
exit 1
