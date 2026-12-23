#!/usr/bin/env bash
# otelcol-health.sh - read-only health check of a running OpenTelemetry
# Collector from its internal metrics and, in Kubernetes, its pods and logs.
# Part of sre-agent-skills (Apache-2.0); see ../SKILL.md.
set -euo pipefail
RO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RO_TOOL="otelcol-health"
# shellcheck source=_ro.sh
. "$RO_DIR/_ro.sh"

usage() {
  cat <<'EOF'
Usage: otelcol-health.sh --metrics-url URL [--interval 30s] [options]
       otelcol-health.sh --k8s -n NAMESPACE -l SELECTOR [--metrics-url URL] [options]

Explains why a collector drops or does not export data. Scrapes the
collector's internal metrics twice, --interval apart, and computes rates:
receiver accepted vs refused, exporter sent vs send_failed vs enqueue_failed,
queue size vs capacity, memory_limiter refusals and process RSS. With --k8s it
also reads the collector pods (restarts, OOM kills) and scans their redacted
logs for export failures, dropped data, a full sending queue and memory
limiter activity. Read-only: GET requests and read-only kubectl only.

Options:
      --metrics-url URL  Internal metrics endpoint (default port 8888, /metrics).
                         In Kubernetes it must already be reachable; see SKILL.md
                         for the kubectl port-forward step a human runs.
      --interval DUR     Time between the two scrapes: 10s, 30s (default), 2m
      --k8s              Also inspect collector pods and logs
  -n, --namespace NS     Namespace of the collector pods (with --k8s)
  -l, --selector SEL     Label selector of the collector pods (with --k8s)
      --context CTX      kubeconfig context to use
      --json             Print the machine-readable report
      --from-dir DIR     Analyze a saved capture instead of live data
      --save-dir DIR     Also save sanitized captures to DIR (for bug reports)
  -h, --help             Show this help

Exit codes: 0 no problems, 1 problems found, 2 usage or access error,
3 refused by the read-only guard.
EOF
}

ro_parse_common "$@"
METRICS_URL=""
INTERVAL="30s"
K8S=0
SELECTOR=""
set -- ${RO_REST[@]+"${RO_REST[@]}"}
while [ $# -gt 0 ]; do
  case "$1" in
    --metrics-url)
      [ $# -ge 2 ] || ro_usage_error "$1 requires a value"
      METRICS_URL="$2"
      shift 2
      ;;
    --metrics-url=*)
      METRICS_URL="${1#*=}"
      shift
      ;;
    --interval)
      [ $# -ge 2 ] || ro_usage_error "$1 requires a value"
      INTERVAL="$2"
      shift 2
      ;;
    --interval=*)
      INTERVAL="${1#*=}"
      shift
      ;;
    --k8s)
      K8S=1
      shift
      ;;
    -l | --selector)
      [ $# -ge 2 ] || ro_usage_error "$1 requires a value"
      SELECTOR="$2"
      shift 2
      ;;
    --selector=*)
      SELECTOR="${1#*=}"
      shift
      ;;
    -*) ro_usage_error "unknown option: $1" ;;
    *) ro_usage_error "unexpected argument: $1" ;;
  esac
done

num="${INTERVAL%[smh]}"
unit="${INTERVAL#"$num"}"
case "$num" in '' | *[!0-9]*) ro_usage_error "--interval must look like 10s, 30s or 2m" ;; esac
case "$unit" in
  m) SECS=$((10#$num * 60)) ;;
  h) SECS=$((10#$num * 3600)) ;;
  *) SECS=$((10#$num)) ;;
esac
if [ "$SECS" -lt 1 ] || [ "$SECS" -gt 600 ]; then ro_usage_error "--interval must be between 1s and 10m"; fi

if [ -z "$RO_FROM_DIR" ]; then
  if [ -z "$METRICS_URL" ] && [ "$K8S" = 0 ]; then ro_usage_error "pass --metrics-url URL or --k8s -n NAMESPACE -l SELECTOR"; fi
  if [ "$K8S" = 1 ] && { [ -z "$RO_NS" ] || [ -z "$SELECTOR" ]; }; then ro_usage_error "--k8s needs -n NAMESPACE and -l SELECTOR"; fi
  if [ "$K8S" = 0 ] && { [ -n "$RO_NS" ] || [ -n "$SELECTOR" ]; }; then ro_usage_error "-n and -l need --k8s"; fi
  if [ -n "$METRICS_URL" ]; then
    case "$METRICS_URL" in http://* | https://*) ;; *) ro_usage_error "--metrics-url must be an http(s) URL" ;; esac
  fi
fi
if [ "$RO_ALL_NS" = 1 ]; then ro_usage_error "-A is not supported; pass -n NAMESPACE"; fi
if [ "$K8S" = 0 ]; then RO_NEEDS_KUBECTL=0; fi
if [ -n "$RO_FROM_DIR" ]; then RO_NEEDS_KUBECTL=0; fi
ro_init

# Which parts to collect: from the flags live, from the capture in a replay.
DO_METRICS=0
DO_PODS=0
if [ -n "$RO_FROM_DIR" ]; then
  [ -f "$RO_FROM_DIR/metrics_first.json" ] && DO_METRICS=1
  [ -f "$RO_FROM_DIR/pods.json" ] && DO_PODS=1
  if [ "$DO_METRICS" = 0 ] && [ "$DO_PODS" = 0 ]; then ro_die 2 "replay: $RO_FROM_DIR has neither metrics_first.json nor pods.json"; fi
else
  [ -n "$METRICS_URL" ] && DO_METRICS=1
  [ "$K8S" = 1 ] && DO_PODS=1
fi

SCOPE_PARTS=""
if [ "$DO_PODS" = 1 ]; then
  collect pods get pods -n "$RO_NS" -l "$SELECTOR" -o json
  ns_label="$RO_NS"
  if [ -z "$ns_label" ]; then
    ns_label=$(jq -r -L "$RO_DIR" 'include "_k8s"; [items[].metadata.namespace // empty] | unique | join(", ")' "$RO_WORK/pods.json")
  fi
  SCOPE_PARTS="namespace $ns_label"
  [ -z "$SELECTOR" ] || SCOPE_PARTS="$SCOPE_PARTS, selector $SELECTOR"
  # Collector containers: image or name mentions otel/collector; else all containers.
  max_pods=10
  while IFS="$(printf '\t')" read -r pod ctr restarted; do
    [ -n "$pod" ] || continue
    [ "$max_pods" -gt 0 ] || break
    max_pods=$((max_pods - 1))
    collect_logs "$pod/$ctr/current" "$pod" -n "$RO_NS" -c "$ctr" --tail=500
    if [ "$restarted" = 1 ]; then
      collect_logs "$pod/$ctr/previous" "$pod" -n "$RO_NS" -c "$ctr" --previous --tail=200
    fi
  done < <(jq -r -L "$RO_DIR" 'include "_k8s"; items[] | . as $p
    | [($p.spec.containers // [])[] | select(((.image // "") + " " + .name) | test("otel|opentelemetry|collector"; "i")) | .name] as $named
    | (if ($named | length) > 0 then $named else [($p.spec.containers // [])[].name] end)[] as $c
    | ([($p.status.containerStatuses // [])[] | select(.name == $c) | (.restartCount // 0)] | first // 0) as $rc
    | "\($p.metadata.name)\t\($c)\t\(if $rc > 0 then 1 else 0 end)"' "$RO_WORK/pods.json")
  ro_default logs '{}'
fi

if [ "$DO_METRICS" = 1 ]; then
  collect_http_text metrics_first "$METRICS_URL"
  if [ -z "$RO_FROM_DIR" ]; then sleep "$SECS"; fi
  collect_http_text metrics_second "$METRICS_URL"
  if [ -n "$RO_FROM_DIR" ] && [ -f "$RO_FROM_DIR/scrape.json" ]; then
    cp "$RO_FROM_DIR/scrape.json" "$RO_WORK/scrape.json"
  else
    url_shown=$(printf '%s' "$METRICS_URL" | redact)
    jq -n --argjson s "$SECS" --arg url "$url_shown" '{interval_seconds: $s, url: $url}' >"$RO_WORK/scrape.json"
  fi
  url_label=$(jq -r '.url // "metrics endpoint"' "$RO_WORK/scrape.json")
  if [ -n "$SCOPE_PARTS" ]; then SCOPE_PARTS="$SCOPE_PARTS; metrics $url_label"; else SCOPE_PARTS="metrics $url_label"; fi
fi
ro_default metrics_first null
ro_default metrics_second null
ro_default scrape null
ro_default pods null
ro_default logs null
RO_SCOPE="$SCOPE_PARTS"

ro_report "$RO_DIR/otelcol-health.jq"
