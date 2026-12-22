#!/usr/bin/env bash
# wait.sh - block until the k8s-pending-pod-scheduling scenario reached the states its tests expect.
set -euo pipefail
# shellcheck source=../../tests/integration/integration_helpers.bash
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/tests/integration/integration_helpers.bash"

unschedulable='any(.status.conditions[]?; .type == "PodScheduled" and .reason == "Unschedulable" and ((.message // "") | test("nodes are available")))'
wait_for_pod sre-pending app=cpu-hog "$unschedulable"
wait_for_pod sre-pending app=no-match "$unschedulable"
wait_for_pod sre-pending app=pvc-user "$unschedulable"

# The ReplicaSet controller reports the quota rejection as a FailedCreate event.
waited=0
until kubectl get events -n sre-pending-quota -o json 2>/dev/null |
  jq -e '[.items[] | select(.reason == "FailedCreate" and ((.message // "") | test("exceeded quota")))] | length > 0' >/dev/null 2>&1; do
  if [ "$waited" -ge 240 ]; then
    echo "timed out waiting for an 'exceeded quota' FailedCreate event in sre-pending-quota" >&2
    kubectl get events -n sre-pending-quota >&2 || true
    exit 1
  fi
  sleep 5
  waited=$((waited + 5))
done
