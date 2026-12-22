#!/usr/bin/env bash
# pending-pods.sh - read-only explanation of pods stuck in Pending and of pods
# that were never created (quota or LimitRange rejections). Part of
# sre-agent-skills (Apache-2.0); see ../SKILL.md.
set -euo pipefail
RO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RO_TOOL="pending-pods"
# shellcheck source=_ro.sh
. "$RO_DIR/_ro.sh"

usage() {
  cat <<'EOF'
Usage: pending-pods.sh -n NAMESPACE [POD...] [options]

Explains why pods stay Pending: parses the scheduler's FailedScheduling
message and cross-checks it against free capacity per node, taints,
nodeSelector and affinity, PersistentVolumeClaims and StorageClasses,
topology spread, host ports, scheduling gates, priority and cluster-autoscaler
events. Also finds pods that were never created because a ResourceQuota or
LimitRange rejected them. Read-only.

Options:
  -n, --namespace NS   Namespace to inspect (required unless --from-dir)
  POD...               Only these pods (default: every Pending pod)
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
PODS=()
set -- ${RO_REST[@]+"${RO_REST[@]}"}
while [ $# -gt 0 ]; do
  case "$1" in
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
else
  collect pods get pods -n "$RO_NS" --field-selector status.phase=Pending -o json
fi
collect nodes get nodes -o json
# Requests already placed on each node (every pod that still holds resources).
collect_opt all_pods get pods -A --field-selector 'status.phase!=Succeeded,status.phase!=Failed' -o json
collect_opt events get events -n "$RO_NS" -o json
collect_opt pvcs get persistentvolumeclaims -n "$RO_NS" -o json
collect_opt storageclasses get storageclasses -o json
collect_opt resourcequotas get resourcequotas -n "$RO_NS" -o json
collect_opt limitranges get limitranges -n "$RO_NS" -o json
collect_opt priorityclasses get priorityclasses -o json
# Owners, to find pods that were never created (FailedCreate on ReplicaSets/StatefulSets).
collect_opt deployments get deployments -n "$RO_NS" -o json
collect_opt replicasets get replicasets -n "$RO_NS" -o json
collect_opt statefulsets get statefulsets -n "$RO_NS" -o json
if [ -z "$RO_NS" ]; then
  ns_list=$(jq -r -s -L "$RO_DIR" 'include "_k8s"; [.[] | items[] | .metadata.namespace // empty] | unique | join(", ")' "$RO_WORK/pods.json" "$RO_WORK/replicasets.json" "$RO_WORK/statefulsets.json")
  RO_SCOPE="namespace $ns_list"
fi

ro_report "$RO_DIR/pending.jq"
