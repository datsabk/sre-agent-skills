#!/usr/bin/env bash
# node-pressure.sh - read-only analysis of NotReady nodes, memory/disk/PID
# pressure, evictions and kubelet version skew. Part of sre-agent-skills
# (Apache-2.0); see ../SKILL.md.
set -euo pipefail
RO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RO_TOOL="node-pressure"
# shellcheck source=_ro.sh
. "$RO_DIR/_ro.sh"

MAX_NODES=50
MAX_POD_NODES=20

usage() {
  cat <<'EOF'
Usage: node-pressure.sh [NODE...] [options]

Explains why nodes are NotReady or under memory, disk or PID pressure, what the
kubelet is evicting, and whether kubelet and kube-proxy versions are within the
supported skew of the API server. Read-only.

Arguments:
  NODE...              Only these nodes (default: every node; at most 50 are
                       analyzed, problem nodes first)

Options:
      --context CTX    kubeconfig context to use
      --json           Print the machine-readable report
      --from-dir DIR   Analyze a saved capture instead of the live cluster
      --save-dir DIR   Also save sanitized captures to DIR (for bug reports)
  -h, --help           Show this help

Pods are read for at most 20 nodes. Node metrics (metrics.k8s.io) are optional.

Exit codes: 0 no problems, 1 problems found, 2 usage or access error,
3 refused by the read-only guard.
EOF
}

ro_parse_common "$@"
NODES=()
set -- ${RO_REST[@]+"${RO_REST[@]}"}
while [ $# -gt 0 ]; do
  case "$1" in
    -*) ro_usage_error "unknown option: $1" ;;
    *[!a-z0-9.-]*) ro_usage_error "invalid node name: $1" ;;
    *)
      NODES+=("$1")
      shift
      ;;
  esac
done
if [ -n "$RO_NS" ] || [ "$RO_ALL_NS" = 1 ]; then
  ro_usage_error "nodes are cluster-scoped; -n and -A are not supported"
fi
ro_init

if [ ${#NODES[@]} -gt 0 ]; then
  collect nodes get nodes "${NODES[@]}" -o json
  if [ ${#NODES[@]} -eq 1 ]; then
    RO_SCOPE="node ${NODES[0]}"
  else
    RO_SCOPE="nodes $(printf '%s, ' "${NODES[@]}" | sed 's/, $//')"
  fi
else
  collect nodes get nodes -o json
  RO_SCOPE="all nodes"
fi

# Which nodes to analyze (problem nodes first, then by name) and which of them
# to read pods for. Derived from nodes.json on every run, live or replay, and
# passed to the analysis as the "selection" capture.
# shellcheck disable=SC2016 # $names are jq variables, not shell expansions
SELECT_JQ='include "_k8s";
  def problem:
    (node_condition("Ready").status // "Unknown") != "True"
    or any((.status.conditions // [])[]; .type != "Ready" and .status == "True")
    or .spec.unschedulable == true;
  $ARGS.positional as $want
  | [$nodes[0] | items[] | select(($want | length) == 0 or (.metadata.name as $n | $want | index($n)) != null)] as $sel
  | ($sel | sort_by((if problem then 0 else 1 end), .metadata.name) | map(.metadata.name)) as $ranked
  | {requested: $want, total: ($sel | length), max_nodes: $max_nodes, max_pod_nodes: $max_pod_nodes,
     analyze: $ranked[0:$max_nodes], pod_nodes: $ranked[0:$max_pod_nodes],
     missing: [$want[] | select(. as $n | ($sel | map(.metadata.name) | index($n)) == null)]}'
SELECTION=$(jq -n -c -L "$RO_DIR" --slurpfile nodes "$RO_WORK/nodes.json" \
  --argjson max_nodes "$MAX_NODES" --argjson max_pod_nodes "$MAX_POD_NODES" \
  "$SELECT_JQ" --args ${NODES[@]+"${NODES[@]}"})
ro_default selection "$SELECTION"

while IFS= read -r node; do
  [ -n "$node" ] || continue
  collect_append node_pods get pods -A --field-selector "spec.nodeName=$node" -o json
done < <(jq -r '.pod_nodes[]' "$RO_WORK/selection.json")
ro_default node_pods null

collect_opt node_events get events -A --field-selector involvedObject.kind=Node -o json
collect_opt pod_events get events -A --field-selector reason=Evicted -o json
collect_opt node_metrics get --raw /apis/metrics.k8s.io/v1beta1/nodes
collect_opt version version -o json

ro_report "$RO_DIR/node-pressure.jq"
