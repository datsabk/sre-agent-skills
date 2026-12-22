#!/usr/bin/env bash
# wait.sh - block until the k8s-pdb-drain-readiness scenario reached the states its tests expect.
set -euo pipefail
# shellcheck source=../../tests/integration/integration_helpers.bash
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/tests/integration/integration_helpers.bash"

# wait_for_json TIMEOUT JQ_FILTER KUBECTL_GET_ARGS... -> poll until the filter is true.
wait_for_json() {
  local timeout="$1" filter="$2" waited=0
  shift 2
  while [ "$waited" -lt "$timeout" ]; do
    if kubectl get "$@" -o json 2>/dev/null | jq -e "$filter" >/dev/null 2>&1; then
      return 0
    fi
    sleep 5
    waited=$((waited + 5))
  done
  echo "timed out after ${timeout}s waiting for kubectl get $*: $filter" >&2
  kubectl get "$@" -o wide >&2 || true
  return 1
}

ready='[.items[] | select(any(.status.conditions[]?; .type == "Ready" and .status == "True"))] | length'
wait_for_json 240 "($ready) == 1" pods -n sre-drain -l app=solo
wait_for_json 240 "($ready) == 2" pods -n sre-drain -l app=pair
wait_for_json 240 "($ready) == 1" pods -n sre-drain -l app=orphan
wait_for_json 240 "($ready) == 1" pods -n sre-drain -l app=scratch
# The disruption controller must have computed the budgets.
wait_for_json 120 '.status.expectedPods == 1 and .status.disruptionsAllowed == 0' pdb solo -n sre-drain
wait_for_json 120 '.status.expectedPods == 2 and .status.disruptionsAllowed == 1' pdb pair -n sre-drain
