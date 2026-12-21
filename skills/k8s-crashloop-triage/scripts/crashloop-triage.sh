#!/usr/bin/env bash
# crashloop-triage.sh - read-only triage of pods that crash-loop, restart or
# fail to start. Part of sre-agent-skills (Apache-2.0); see ../SKILL.md.
set -euo pipefail
RO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RO_TOOL="crashloop-triage"
# shellcheck source=_ro.sh
. "$RO_DIR/_ro.sh"

usage() {
  cat <<'EOF'
Usage: crashloop-triage.sh -n NAMESPACE [POD...] [-l SELECTOR] [options]

Explains why pods crash-loop, restart or fail to start: image pull errors,
configuration errors, exit codes and probe kills. Read-only.

Options:
  -n, --namespace NS   Namespace to inspect (required unless --from-dir)
  -l, --selector SEL   Only pods matching this label selector
  POD...               Only these pods
      --context CTX    kubeconfig context to use
      --json           Print the machine-readable report
      --from-dir DIR   Analyze a saved capture instead of the live cluster
      --save-dir DIR   Also save sanitized captures to DIR (for bug reports)
  -h, --help           Show this help

Exit codes: 0 no problems, 1 problems found, 2 usage or access error,
3 refused by the read-only guard.
EOF
}

ro_parse_common "$@"
SELECTOR=""
PODS=()
set -- ${RO_REST[@]+"${RO_REST[@]}"}
while [ $# -gt 0 ]; do
  case "$1" in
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
    *)
      PODS+=("$1")
      shift
      ;;
  esac
done
if [ -z "$RO_FROM_DIR" ] && [ -z "$RO_NS" ]; then ro_usage_error "-n NAMESPACE is required"; fi
if [ "$RO_ALL_NS" = 1 ]; then ro_usage_error "-A is not supported; pass -n NAMESPACE"; fi
ro_init
RO_SCOPE="namespace $RO_NS"

if [ ${#PODS[@]} -gt 0 ]; then
  collect pods get pods -n "$RO_NS" "${PODS[@]}" -o json
elif [ -n "$SELECTOR" ]; then
  collect pods get pods -n "$RO_NS" -l "$SELECTOR" -o json
else
  collect pods get pods -n "$RO_NS" -o json
fi
if [ -z "$RO_NS" ]; then
  RO_SCOPE="namespace $(jq -r -L "$RO_DIR" 'include "_k8s"; [items[].metadata.namespace // empty] | unique | join(", ")' "$RO_WORK/pods.json")"
fi
collect_opt events get events -n "$RO_NS" -o json

# Logs for containers that restarted or terminated (live mode reads up to 20).
max_logs=20
while IFS="$(printf '\t')" read -r pod ctr; do
  [ -n "$pod" ] || continue
  [ "$max_logs" -gt 0 ] || break
  max_logs=$((max_logs - 1))
  collect_logs "$pod/$ctr/previous" "$pod" -n "$RO_NS" -c "$ctr" --previous --tail=200
  collect_logs "$pod/$ctr/current" "$pod" -n "$RO_NS" -c "$ctr" --tail=50
done < <(jq -r -L "$RO_DIR" 'include "_k8s"; items[] | container_views
  | select((.status.restartCount // 0) > 0 or .status.state.terminated != null or (.status.state.waiting.reason // "") == "CrashLoopBackOff")
  | "\(.pod)\t\(.name)"' "$RO_WORK/pods.json")
ro_default logs '{}'

ro_report "$RO_DIR/crashloop.jq"
