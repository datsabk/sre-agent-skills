#!/usr/bin/env bash
# oom-forensics.sh - read-only analysis of OOM kills, memory evictions and
# memory risk. Part of sre-agent-skills (Apache-2.0); see ../SKILL.md.
set -euo pipefail
RO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RO_TOOL="oom-forensics"
# shellcheck source=_ro.sh
. "$RO_DIR/_ro.sh"

usage() {
  cat <<'EOF'
Usage: oom-forensics.sh -n NAMESPACE [POD...] [-l SELECTOR] [options]

Explains OOMKilled containers, exit code 137, memory evictions and memory risk:
limits vs working set, runtime heap settings, node memory pressure, overcommit
and kernel OOM events. Read-only.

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

# Nodes hosting the selected pods (at most 10), their pods and node events.
NODES=()
while IFS= read -r node; do
  [ -n "$node" ] && NODES+=("$node")
done < <(jq -r -L "$RO_DIR" 'include "_k8s"; [items[].spec.nodeName // empty] | unique | .[0:10][]' "$RO_WORK/pods.json")
if [ ${#NODES[@]} -gt 0 ]; then
  collect_opt nodes get nodes "${NODES[@]}" -o json
  for node in "${NODES[@]}"; do
    collect_append node_pods get pods -A --field-selector "spec.nodeName=$node" -o json
  done
fi
ro_default nodes null
ro_default node_pods null
collect_opt node_events get events -n default --field-selector involvedObject.kind=Node -o json
collect_opt metrics get --raw "/apis/metrics.k8s.io/v1beta1/namespaces/$RO_NS/pods"

ro_report "$RO_DIR/oom.jq"
