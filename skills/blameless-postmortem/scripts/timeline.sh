#!/usr/bin/env bash
# timeline.sh - merge Kubernetes events, Alertmanager alerts and a change log
# into one UTC-sorted incident timeline for a postmortem. Read-only.
# Part of sre-agent-skills (Apache-2.0); see ../SKILL.md.
set -euo pipefail
RO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RO_TOOL="timeline"
# shellcheck source=_ro.sh
. "$RO_DIR/_ro.sh"
RO_NEEDS_KUBECTL=0

usage() {
  cat <<'EOF'
Usage: timeline.sh [--events FILE | -n NAMESPACE | -A] [--alerts FILE] [--changes FILE] [options]

Builds one UTC-sorted incident timeline (a Markdown table) from:
  - Kubernetes events: a `kubectl get events -o json` file, or read live with -n/-A
  - Alertmanager alerts: an /api/v2/alerts export or webhook payload(s)
  - a change log: JSON lines (or an array) of {"time", "actor", "action"}
Repeated events are collapsed with a count and first/last seen. Kubernetes keeps
events for only about 1 hour by default (kube-apiserver --event-ttl), so capture
them during the incident. Read-only.

Sources (at least one):
      --events FILE    Kubernetes events JSON (core/v1 or events.k8s.io/v1)
  -n, --namespace NS   Read events live from this namespace (kubectl get events)
  -A, --all-namespaces Read events live from every namespace
      --alerts FILE    Alertmanager alerts JSON
      --changes FILE   Change log, JSON lines or a JSON array

Options:
      --since TIME     Only entries at or after TIME (ISO 8601 with Z or an offset)
      --until TIME     Only entries at or before TIME
      --context CTX    kubeconfig context for -n/-A
      --json           Print the machine-readable report
      --from-dir DIR   Analyze a saved capture instead of the sources
      --save-dir DIR   Also save sanitized captures to DIR
  -h, --help           Show this help

Exit codes: 0 timeline built, 1 data problems found (for example expired
events), 2 usage or input error, 3 refused by the read-only guard.
EOF
}

ro_parse_common "$@"
EVENTS_FILE=""
ALERTS_FILE=""
CHANGES_FILE=""
SINCE=""
UNTIL=""
set -- ${RO_REST[@]+"${RO_REST[@]}"}
while [ $# -gt 0 ]; do
  case "$1" in
    --events | --alerts | --changes | --since | --until)
      [ $# -ge 2 ] || ro_usage_error "$1 requires a value"
      case "$1" in
        --events) EVENTS_FILE="$2" ;;
        --alerts) ALERTS_FILE="$2" ;;
        --changes) CHANGES_FILE="$2" ;;
        --since) SINCE="$2" ;;
        --until) UNTIL="$2" ;;
      esac
      shift 2
      ;;
    --events=* | --alerts=* | --changes=* | --since=* | --until=*)
      set -- "${1%%=*}" "${1#*=}" "${@:2}"
      ;;
    *) ro_usage_error "unknown argument: $1" ;;
  esac
done

LIVE_EVENTS=0
if [ -n "$RO_NS" ] || [ "$RO_ALL_NS" = 1 ]; then LIVE_EVENTS=1; fi
if [ -n "$RO_FROM_DIR" ]; then
  if [ -n "$EVENTS_FILE$ALERTS_FILE$CHANGES_FILE" ] || [ "$LIVE_EVENTS" = 1 ]; then
    ro_usage_error "--from-dir replays saved captures; do not combine it with --events, --alerts, --changes, -n or -A"
  fi
else
  if [ -n "$EVENTS_FILE" ] && [ "$LIVE_EVENTS" = 1 ]; then
    ro_usage_error "use either --events FILE or -n/-A, not both"
  fi
  if [ -z "$EVENTS_FILE$ALERTS_FILE$CHANGES_FILE" ] && [ "$LIVE_EVENTS" = 0 ]; then
    ro_usage_error "give at least one source: --events FILE, -n NAMESPACE, --alerts FILE or --changes FILE"
  fi
fi
time_re='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}(:[0-9]{2})?(\.[0-9]+)?(Z|[+-][0-9]{2}:?[0-9]{2})$'
for t in "$SINCE" "$UNTIL"; do
  if [ -n "$t" ] && ! [[ "$t" =~ $time_re ]]; then
    ro_usage_error "--since/--until must be ISO 8601 with Z or an offset, for example 2026-01-01T10:00:00Z: $t"
  fi
done
if [ "$LIVE_EVENTS" = 1 ] && [ -z "$RO_FROM_DIR" ]; then RO_NEEDS_KUBECTL=1; fi
ro_init

# to_utc: jq filter turning ISO times with an offset into UTC "Z" times, so that
# saved captures are rebased consistently (the sanitizer rebases "Z" times only).
# shellcheck disable=SC2016 # jq program: $c is a jq variable
TO_UTC='def to_utc:
  if type != "string" then .
  else (capture("^(?<d>[0-9]{4}-[0-9]{2}-[0-9]{2})[T ](?<t>[0-9]{2}:[0-9]{2})(?<s>:[0-9]{2})?(\\.[0-9]+)?(?<sg>[+-])(?<h>[0-9]{2}):?(?<m>[0-9]{2})$") // null) as $c
    | if $c == null then .
      else (try (("\($c.d)T\($c.t)\(if ($c.s // "") == "" then ":00" else $c.s end)Z" | fromdateiso8601)
                 - (($c.h | tonumber) * 3600 + ($c.m | tonumber) * 60) * (if $c.sg == "-" then -1 else 1 end) | todate)
            catch .)
      end
  end;'

# optional_source NAME FILE -> capture NAME from FILE (or from --from-dir), else null.
optional_source() {
  local name="$1" file="$2"
  if [ -n "$RO_FROM_DIR" ]; then
    if [ -f "$RO_FROM_DIR/$name.json" ]; then collect_files "$name"; fi
  elif [ -n "$file" ]; then
    collect_files "$name" "$file"
  fi
  ro_default "$name" null
}

if [ "$LIVE_EVENTS" = 1 ] && [ -z "$RO_FROM_DIR" ]; then
  if [ "$RO_ALL_NS" = 1 ]; then
    collect_opt events get events -A -o json
  else
    collect_opt events get events -n "$RO_NS" -o json
  fi
fi
optional_source events "$EVENTS_FILE"
optional_source alerts "$ALERTS_FILE"
optional_source changes "$CHANGES_FILE"
if [ -n "$CHANGES_FILE" ] && [ -z "$RO_FROM_DIR" ]; then
  # Keep the source timezone next to the normalized time (no zone = "none").
  jq "$TO_UTC"'
    map(.docs |= map((if type == "array" then . else [.] end)
      | map(if type == "object" and ((.time // .timestamp) | type) == "string" then
              ((.time // .timestamp) | capture("(?<z>Z|z|[+-][0-9]{2}:?[0-9]{2})$") // {z: "none"}) as $zone
              | . + {time: ((.time // .timestamp) | to_utc), time_zone: $zone.z} | del(.timestamp)
            else . end)))' "$RO_WORK/changes.json" >"$RO_WORK/.changes" && mv "$RO_WORK/.changes" "$RO_WORK/changes.json"
fi
jq -n --arg since "$SINCE" --arg until "$UNTIL" "$TO_UTC"'
  {since: (if $since == "" then null else ($since | to_utc) end),
   until: (if $until == "" then null else ($until | to_utc) end)}' >"$RO_WORK/options.json"

sources=""
if [ "$(jq -c . "$RO_WORK/events.json")" != null ]; then
  if [ "$LIVE_EVENTS" = 1 ]; then
    if [ "$RO_ALL_NS" = 1 ]; then sources="Kubernetes events (all namespaces)"; else sources="Kubernetes events (namespace $RO_NS)"; fi
  else
    sources="Kubernetes events"
  fi
fi
if [ "$(jq -c . "$RO_WORK/alerts.json")" != null ]; then sources="${sources:+$sources, }Alertmanager alerts"; fi
if [ "$(jq -c . "$RO_WORK/changes.json")" != null ]; then sources="${sources:+$sources, }change log"; fi
RO_SCOPE="${sources:-no sources}"
if [ -n "$SINCE$UNTIL" ]; then RO_SCOPE="$RO_SCOPE; ${SINCE:-start} to ${UNTIL:-end}"; fi

ro_report "$RO_DIR/timeline.jq"
