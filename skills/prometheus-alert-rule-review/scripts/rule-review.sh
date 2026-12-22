#!/usr/bin/env bash
# rule-review.sh - read-only review of Prometheus alerting and recording rules
# (plain rule files and PrometheusRule custom resources). Part of
# sre-agent-skills (Apache-2.0); see ../SKILL.md.
# shellcheck disable=SC2016 # jq programs are single-quoted on purpose
set -euo pipefail
RO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RO_TOOL="rule-review"
# shellcheck source=_ro.sh
. "$RO_DIR/_ro.sh"

usage() {
  cat <<'EOF'
Usage: rule-review.sh FILE... [--scrape-interval 30s] [options]

Reviews Prometheus rule files and PrometheusRule resources for fragile, noisy
or wrong rules: rate() on gauges, counters without rate(), short range windows,
histogram_quantile() without le, missing for:/severity/annotations, labels lost
by aggregation, duplicates, naming, catch-all matchers and missing absent() or
dead man's switch alerts. Runs `promtool check rules` when it is installed.
Reads files only; never changes or applies them.

Options:
  FILE...                    Rule files (.yaml, .yml or .json)
      --scrape-interval DUR  Scrape interval the rules assume (default 30s)
      --json                 Print the machine-readable report
      --from-dir DIR         Analyze a saved capture instead of the files
      --save-dir DIR         Also save the parsed inputs and promtool output to DIR
  -h, --help                 Show this help

Exit codes: 0 no problems, 1 problems found, 2 usage or input error,
3 refused by the read-only guard.
EOF
}

ro_parse_common "$@"
SCRAPE="30s"
FILES=()
set -- ${RO_REST[@]+"${RO_REST[@]}"}
while [ $# -gt 0 ]; do
  case "$1" in
    --scrape-interval)
      if [ $# -lt 2 ] || [ -z "$2" ]; then ro_usage_error "$1 requires a value"; fi
      SCRAPE="$2"
      shift 2
      ;;
    --scrape-interval=*)
      SCRAPE="${1#*=}"
      shift
      ;;
    -*) ro_usage_error "unknown option: $1" ;;
    *)
      FILES+=("$1")
      shift
      ;;
  esac
done
if [ -n "$RO_NS" ] || [ "$RO_ALL_NS" = 1 ] || [ -n "$RO_CONTEXT" ]; then
  ro_usage_error "-n, -A and --context do not apply; pass rule FILEs"
fi
if ! [[ "$SCRAPE" =~ ^([0-9]+(ms|s|m|h))+$ ]] || [[ "$SCRAPE" =~ ^0+(ms|s|m|h)$ ]]; then
  ro_usage_error "--scrape-interval must be a Prometheus duration such as 15s or 1m"
fi
if [ -z "$RO_FROM_DIR" ] && [ ${#FILES[@]} -eq 0 ]; then ro_usage_error "at least one rule FILE is required"; fi

RO_NEEDS_KUBECTL=0
ro_init
jq -n --arg s "$SCRAPE" '{scrape_interval: $s}' >"$RO_WORK/options.json"

collect_files rules ${FILES[@]+"${FILES[@]}"}
RO_SCOPE="rule files $(jq -r '[.[].path] | join(", ")' "$RO_WORK/rules.json")"
n_rules=$(jq '[.[].docs[] | objects | (.groups // .spec.groups // ([.items[]? | .spec.groups // empty] | add) // [])[]? | (.rules // [])[]] | length' "$RO_WORK/rules.json")
if [ "$n_rules" -eq 0 ]; then
  ro_die 2 "no rules found: expected Prometheus rule files (groups:) or PrometheusRule resources (spec.groups)"
fi

# promtool check rules: live mode only; its output is a capture so replay stays
# deterministic. PrometheusRule resources are checked through their spec.
run_promtool() {
  local out="$RO_WORK/promtool.json" k=0 f base n i target rc
  if [ -n "$RO_FROM_DIR" ]; then
    if [ -f "$RO_FROM_DIR/promtool.json" ]; then cp "$RO_FROM_DIR/promtool.json" "$out"; else echo null >"$out"; fi
    return 0
  fi
  if ! command -v promtool >/dev/null 2>&1; then
    echo '{"available": false}' >"$out"
    return 0
  fi
  mkdir -p "$RO_WORK/promtool"
  : >"$RO_WORK/.pt-results"
  for f in "${FILES[@]}"; do
    base="${f##*/}"
    if jq -e --argjson k "$k" '.[$k].docs | length == 1 and (.[0] | type == "object" and has("groups"))' "$RO_WORK/rules.json" >/dev/null; then
      rc=0
      promtool check rules "$f" >"$RO_WORK/.pt-out" 2>&1 || rc=$?
      jq -n --arg t "$base" --argjson rc "$rc" --rawfile o "$RO_WORK/.pt-out" --arg p "$f" \
        '{target: $t, exit_code: $rc, output: ($o | split($p) | join($t))}' >>"$RO_WORK/.pt-results"
    else
      n=$(jq --argjson k "$k" '.[$k].docs | length' "$RO_WORK/rules.json")
      i=0
      while [ "$i" -lt "$n" ]; do
        target=$(jq -r --argjson k "$k" --argjson i "$i" --arg b "$base" \
          '.[$k].docs[$i] | if type != "object" then empty elif has("groups") then "\($b) document \($i + 1)"
           elif .kind == "PrometheusRule" then "\($b) PrometheusRule/\(.metadata.namespace // "default")/\(.metadata.name // "unnamed")" else empty end' "$RO_WORK/rules.json")
        if [ -n "$target" ]; then
          jq --argjson k "$k" --argjson i "$i" \
            '.[$k].docs[$i] | {groups: ((.groups // .spec.groups // []) | map(del(.partial_response_strategy)))}' \
            "$RO_WORK/rules.json" >"$RO_WORK/promtool/doc.yaml"
          rc=0
          promtool check rules "$RO_WORK/promtool/doc.yaml" >"$RO_WORK/.pt-out" 2>&1 || rc=$?
          jq -n --arg t "$target" --argjson rc "$rc" --rawfile o "$RO_WORK/.pt-out" --arg p "$RO_WORK/promtool/doc.yaml" \
            '{target: $t, exit_code: $rc, output: ($o | split($p) | join($t))}' >>"$RO_WORK/.pt-results"
        fi
        i=$((i + 1))
      done
    fi
    k=$((k + 1))
  done
  jq -s --arg v "$(promtool --version 2>&1 | sed -n 's/^promtool, version \([^ ]*\).*/\1/p' | head -n 1)" \
    '{available: true, version: $v, results: .}' "$RO_WORK/.pt-results" >"$out"
}
run_promtool

ro_report "$RO_DIR/rules.jq"
