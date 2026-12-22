#!/usr/bin/env bash
# slo-burn-rate.sh - generate Prometheus recording rules and multi-window,
# multi-burn-rate alerts for one SLO (Google SRE Workbook, "Alerting on SLOs"),
# or explain their error-budget math. Reads no cluster and no Prometheus.
# Part of sre-agent-skills (Apache-2.0); see ../SKILL.md.
set -euo pipefail
RO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RO_TOOL="slo-burn-rate"
# shellcheck source=_ro.sh
. "$RO_DIR/_ro.sh"
RO_NEEDS_KUBECTL=0

usage() {
  cat <<'EOF'
Usage: slo-burn-rate.sh --service NAME --objective PERCENT --errors PROMQL --total PROMQL [options]

Prints Prometheus rules YAML for one SLO: recording rules
slo:sli_error:ratio_rate<range> for 5m, 30m, 1h, 2h, 6h, 1d and 3d, and
multi-window, multi-burn-rate alerts (Google SRE Workbook, "Alerting on SLOs"):
page at 14.4x over 1h and 5m or 6x over 6h and 30m, ticket at 3x over 1d and
2h or 1x over 3d and 6h. Threshold = burn rate x (1 - objective).
Reads no cluster and no Prometheus.

SLO:
      --service NAME       Service name; becomes the service label (required)
      --objective PERCENT  Target between 0 and 100, exclusive, for example 99.9 (required)
      --window DURATION    SLO window as Nd, Nw or Nh, at least 3d (default 30d)
      --errors PROMQL      Rate of bad events, with {{range}} as the range (required)
      --total PROMQL       Rate of all events, with {{range}} as the range (required)
      --labels K=V,...     Extra labels on every rule, for example team=payments,slo=availability

Output:
      --explain            Print a Markdown report of the error budget and each alert instead
      --json               Print that report as JSON (implies --explain)
      --from-dir DIR       Read the SLO from DIR/slo.json instead of the SLO flags
      --save-dir DIR       Also save the SLO as DIR/slo.json (plus meta.json)
  -h, --help               Show this help

Example:
  slo-burn-rate.sh --service checkout --objective 99.9 --window 30d \
    --errors 'sum(rate(http_requests_total{job="checkout",code=~"5.."}[{{range}}]))' \
    --total 'sum(rate(http_requests_total{job="checkout"}[{{range}}]))' >checkout-slo.rules.yaml

When promtool is installed, the generated rules are checked with
`promtool check rules` before they are printed.

Exit codes: 0 rules or report printed, 1 the report found a problem (an alert
that can never fire), 2 usage error or rules rejected by promtool, 3 refused by
the read-only guard.
EOF
}

ro_parse_common "$@"
SERVICE=""
OBJECTIVE=""
WINDOW=""
ERRORS=""
TOTAL=""
LABELS=""
EXPLAIN=0
SPEC_FLAGS=0
set -- ${RO_REST[@]+"${RO_REST[@]}"}
while [ $# -gt 0 ]; do
  case "$1" in
    --service | --objective | --window | --errors | --total | --labels)
      [ $# -ge 2 ] || ro_usage_error "$1 requires a value"
      case "$1" in
        --service) SERVICE="$2" ;;
        --objective) OBJECTIVE="$2" ;;
        --window) WINDOW="$2" ;;
        --errors) ERRORS="$2" ;;
        --total) TOTAL="$2" ;;
        --labels) LABELS="$2" ;;
      esac
      SPEC_FLAGS=1
      shift 2
      ;;
    --service=* | --objective=* | --window=* | --errors=* | --total=* | --labels=*)
      set -- "${1%%=*}" "${1#*=}" "${@:2}"
      ;;
    --explain)
      EXPLAIN=1
      shift
      ;;
    *) ro_usage_error "unknown argument: $1" ;;
  esac
done
if [ -n "$RO_NS" ] || [ "$RO_ALL_NS" = 1 ] || [ -n "$RO_CONTEXT" ]; then
  ro_usage_error "-n, -A and --context do not apply: this script reads no cluster"
fi
if [ -n "$RO_FROM_DIR" ] && [ "$SPEC_FLAGS" = 1 ]; then
  ro_usage_error "--from-dir reads the SLO from slo.json; do not combine it with SLO flags"
fi
if [ "$RO_JSON" = 1 ]; then EXPLAIN=1; fi

# validate_spec -> usage error (exit 2) unless every SLO field is valid.
validate_spec() {
  local re pair key val seen="," labels_left
  local -a pairs
  [ -n "$SERVICE" ] || ro_usage_error "--service is required"
  case "$SERVICE" in
    *[!A-Za-z0-9_.:-]*) ro_usage_error "--service may contain only letters, digits, '_', '.', ':' and '-': $SERVICE" ;;
  esac
  OBJECTIVE="${OBJECTIVE%\%}"
  [ -n "$OBJECTIVE" ] || ro_usage_error "--objective is required, for example --objective 99.9"
  re='^[0-9]{1,2}(\.[0-9]{1,6})?$'
  if ! [[ "$OBJECTIVE" =~ $re ]]; then
    ro_usage_error "--objective must be a percentage between 0 and 100 (exclusive) with at most 6 decimals, for example 99.9: $OBJECTIVE"
  fi
  case "$OBJECTIVE" in
    *[1-9]*) ;;
    *) ro_usage_error "--objective must be greater than 0: $OBJECTIVE" ;;
  esac
  [ -n "$WINDOW" ] || WINDOW="30d"
  re='^[1-9][0-9]{0,3}[hdw]$'
  if ! [[ "$WINDOW" =~ $re ]]; then
    ro_usage_error "--window must look like 30d, 4w or 720h: $WINDOW"
  fi
  local num="${WINDOW%?}" unit="${WINDOW#"${WINDOW%?}"}" hours
  case "$unit" in
    h) hours=$num ;;
    d) hours=$((num * 24)) ;;
    *) hours=$((num * 168)) ;;
  esac
  if [ "$hours" -lt 72 ]; then
    ro_usage_error "--window must be at least 3d, the longest alert window: $WINDOW"
  fi
  case "$ERRORS" in
    '') ro_usage_error "--errors is required" ;;
    *'{{range}}'*) ;;
    *) ro_usage_error "--errors must contain {{range}} where the range goes, for example rate(x[{{range}}])" ;;
  esac
  case "$TOTAL" in
    '') ro_usage_error "--total is required" ;;
    *'{{range}}'*) ;;
    *) ro_usage_error "--total must contain {{range}} where the range goes, for example rate(x[{{range}}])" ;;
  esac
  [ -n "$LABELS" ] || return 0
  case "$LABELS" in
    *$'\n'* | ,* | *, | *,,*) ro_usage_error "--labels must be K=V pairs separated by commas: $LABELS" ;;
  esac
  labels_left="$LABELS"
  pairs=()
  while [ -n "$labels_left" ]; do
    pairs+=("${labels_left%%,*}")
    case "$labels_left" in
      *,*) labels_left="${labels_left#*,}" ;;
      *) labels_left="" ;;
    esac
  done
  re='^[A-Za-z_][A-Za-z0-9_]*$'
  for pair in "${pairs[@]}"; do
    case "$pair" in
      *=*) ;;
      *) ro_usage_error "--labels entry is not K=V: $pair" ;;
    esac
    key="${pair%%=*}"
    val="${pair#*=}"
    if ! [[ "$key" =~ $re ]] || [ "${key#__}" != "$key" ]; then
      ro_usage_error "--labels: invalid label name: $key"
    fi
    case "$key" in
      service | severity | alertname) ro_usage_error "--labels: $key is set by the script; use --service for the service" ;;
    esac
    case "$val" in
      '' | *'"'* | *\\*) ro_usage_error "--labels: the value of $key must be non-empty and contain no quotes or backslashes" ;;
    esac
    case "$seen" in
      *",$key,"*) ro_usage_error "--labels: duplicate label $key" ;;
    esac
    seen="$seen$key,"
  done
}

ro_init

if [ -n "$RO_FROM_DIR" ]; then
  spec="$RO_FROM_DIR/slo.json"
  [ -f "$spec" ] || ro_die 2 "replay: required capture slo.json is missing in $RO_FROM_DIR"
  jq -e 'type == "object"' "$spec" >/dev/null 2>&1 || ro_die 2 "replay: $spec is not a JSON object"
  SERVICE=$(jq -r '.service // "" | tostring' "$spec")
  OBJECTIVE=$(jq -r '.objective // "" | tostring' "$spec")
  WINDOW=$(jq -r '.window // "" | tostring' "$spec")
  ERRORS=$(jq -r '.errors // "" | tostring' "$spec")
  TOTAL=$(jq -r '.total // "" | tostring' "$spec")
  LABELS=$(jq -r '(.labels // {}) | to_entries | map("\(.key)=\(.value)") | join(",")' "$spec")
fi
validate_spec

# The parsed SLO is this script's only capture, so --save-dir and --from-dir work.
jq -n --arg service "$SERVICE" --arg objective "$OBJECTIVE" --arg window "$WINDOW" \
  --arg errors "$ERRORS" --arg total "$TOTAL" --arg labels "$LABELS" '
  {service: $service, objective: $objective, window: $window, errors: $errors, total: $total,
   labels: (if $labels == "" then {}
            else ($labels | split(",") | map(index("=") as $i | {key: .[0:$i], value: .[($i + 1):]}) | from_entries)
            end)}' >"$RO_WORK/slo.json"
RO_SCOPE="SLO $SERVICE, $OBJECTIVE% over $WINDOW"

if [ "$EXPLAIN" = 1 ]; then
  ro_report "$RO_DIR/slo.jq"
fi

if ! jq -n -L "$RO_DIR" --arg now "$RO_NOW" --arg scope "$RO_SCOPE" --slurpfile slo "$RO_WORK/slo.json" \
  -f "$RO_DIR/slo.jq" >"$RO_WORK/.analysis" 2>"$RO_WORK/.err"; then
  ro_die 2 "analysis failed: $(_ro_err_text)"
fi
jq -r '.yaml' "$RO_WORK/.analysis" >"$RO_WORK/rules.yaml"
while IFS= read -r warning; do
  [ -n "$warning" ] && ro_warn "$warning"
done < <(jq -r '.warnings[]' "$RO_WORK/.analysis")
if command -v promtool >/dev/null 2>&1; then
  if ! promtool check rules "$RO_WORK/rules.yaml" >"$RO_WORK/.promtool" 2>&1; then
    ro_die 2 "promtool check rules rejected the generated rules (check --errors and --total): $(tr '\n' ' ' <"$RO_WORK/.promtool" | cut -c1-600)"
  fi
fi
_ro_save_captures
cat "$RO_WORK/rules.yaml"
