#!/usr/bin/env bash
# drain-readiness.sh - read-only check of whether draining nodes would block
# (PodDisruptionBudgets, unmanaged pods) or cause an outage (single replicas,
# local volumes, emptyDir data, missing capacity). Part of sre-agent-skills
# (Apache-2.0); see ../SKILL.md.
set -euo pipefail
RO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RO_TOOL="drain-readiness"
# shellcheck source=_ro.sh
. "$RO_DIR/_ro.sh"

# Pods are read per node; at most this many nodes are inspected per run.
MAX_NODES=20

usage() {
  cat <<'EOF'
Usage: drain-readiness.sh (--node NODE... | --all-nodes) [options]

Predicts what `kubectl drain` would do to each node: PodDisruptionBudgets that
block evictions, pods matched by several PDBs, unmanaged pods, emptyDir data,
local volumes, single replicas, long grace periods and whether the other nodes
have room for the evicted pods. Prints a READY / RISKY / BLOCKED verdict per
node and the exact drain command for a human to run. Read-only.

Options:
      --node NODE      Node to check (repeatable; extra positional names are nodes too)
      --all-nodes      Check every node (the first 20 by name)
      --context CTX    kubeconfig context to use
      --json           Print the machine-readable report
      --from-dir DIR   Analyze a saved capture instead of the live cluster
      --save-dir DIR   Also save sanitized captures to DIR (for bug reports)
  -h, --help           Show this help

Exit codes: 0 ready (no problems), 1 problems found, 2 usage or access error,
3 refused by the read-only guard.
EOF
}

ro_parse_common "$@"
NODES=()
ALL_NODES=0
set -- ${RO_REST[@]+"${RO_REST[@]}"}
while [ $# -gt 0 ]; do
  case "$1" in
    --node)
      [ $# -ge 2 ] || ro_usage_error "$1 requires a value"
      NODES+=("$2")
      shift 2
      ;;
    --node=*)
      NODES+=("${1#*=}")
      shift
      ;;
    --all-nodes)
      ALL_NODES=1
      shift
      ;;
    -*) ro_usage_error "unknown option: $1" ;;
    *)
      NODES+=("$1")
      shift
      ;;
  esac
done
if [ -n "$RO_NS" ] || [ "$RO_ALL_NS" = 1 ]; then
  ro_usage_error "-n/-A are not supported: a drain is per node; pass --node NODE or --all-nodes"
fi
if [ "$ALL_NODES" = 1 ] && [ ${#NODES[@]} -gt 0 ]; then
  ro_usage_error "--node and --all-nodes cannot be combined"
fi
if [ -z "$RO_FROM_DIR" ] && [ "$ALL_NODES" = 0 ] && [ ${#NODES[@]} -eq 0 ]; then
  ro_usage_error "pass --node NODE or --all-nodes"
fi
ro_init

collect nodes get nodes -o json

# Targets and the nodes whose pods are read (targets first, then other Ready,
# schedulable nodes for the capacity check), at most MAX_NODES in total.
# In replay mode the saved selection is reused unless nodes are given.
saved_scope=null
if [ -n "$RO_FROM_DIR" ] && [ -f "$RO_FROM_DIR/drain_scope.json" ]; then
  saved_scope=$(jq -c . "$RO_FROM_DIR/drain_scope.json")
fi
scope_json=$(jq -c -L "$RO_DIR" --argjson all "$ALL_NODES" --argjson max "$MAX_NODES" --argjson saved "$saved_scope" '
  include "_k8s";
  def dedupe: reduce .[] as $x ([]; if index($x) == null then . + [$x] else . end);
  (items | map(.metadata.name) | sort) as $names
  | (items | map(select((node_condition("Ready").status // "") == "True" and (.spec.unschedulable // false) == false) | .metadata.name) | sort) as $ready
  | ($ARGS.positional | dedupe) as $asked
  | {missing: [$asked[] | select(. as $n | ($names | index($n)) == null)],
     targets: (if $all == 1 then $names[0:$max]
               elif ($asked | length) > 0 then $asked
               elif $saved != null then $saved.targets
               else $names[0:$max] end),
     total: ($names | length)}
  | .truncated = (if $saved != null and ($asked | length) == 0 and $all == 0 then ($saved.truncated // false)
                  else (($asked | length) == 0 and .total > $max) end)
  | .inspected = (if $saved != null then $saved.inspected else (.targets + $ready | dedupe | .[0:$max]) end)
  | .label = (if (.targets | length) == 1 then "node \(.targets[0])"
              elif .truncated then "first \(.targets | length) of \(.total) nodes"
              elif (.targets | length) == .total and ($asked | length) == 0 then "all \(.total) nodes"
              else "nodes \(.targets | join(", "))" end)
' "$RO_WORK/nodes.json" --args ${NODES[@]+"${NODES[@]}"}) || ro_die 2 "cannot read the node list"
missing=$(jq -r '.missing | join(", ")' <<<"$scope_json")
[ -z "$missing" ] || ro_die 2 "node(s) not found: $missing"
ro_default drain_scope "$(jq -c '{targets, inspected, total, truncated}' <<<"$scope_json")"
RO_SCOPE=$(jq -r '.label' <<<"$scope_json")

while IFS= read -r node; do
  [ -n "$node" ] || continue
  collect_append node_pods get pods -A --field-selector "spec.nodeName=$node" -o json
done < <(jq -r '.inspected[]' <<<"$scope_json")
ro_default node_pods null

collect pdbs get poddisruptionbudgets -A -o json
collect_opt replicasets get replicasets -A -o json
collect_opt deployments get deployments -A -o json
collect_opt statefulsets get statefulsets -A -o json
collect_opt pvcs get persistentvolumeclaims -A -o json
collect_opt pvs get persistentvolumes -o json

ro_report "$RO_DIR/drain.jq"
