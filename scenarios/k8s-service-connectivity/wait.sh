#!/usr/bin/env bash
# wait.sh - block until the k8s-service-connectivity scenario reached the states its tests expect.
set -euo pipefail
# shellcheck source=../../tests/integration/integration_helpers.bash
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/tests/integration/integration_helpers.bash"

# wait_for_slices SERVICE JQ_FILTER [TIMEOUT] -> poll the Service's EndpointSlices in sre-svc.
wait_for_slices() {
  local svc="$1" filter="$2" timeout="${3:-180}" waited=0
  while [ "$waited" -lt "$timeout" ]; do
    if kubectl get endpointslices -n sre-svc -l "kubernetes.io/service-name=$svc" -o json 2>/dev/null |
      jq -e "($filter) == true" >/dev/null 2>&1; then
      return 0
    fi
    sleep 5
    waited=$((waited + 5))
  done
  echo "timed out after ${timeout}s waiting for EndpointSlices of sre-svc/$svc: $filter" >&2
  kubectl get endpointslices -n sre-svc -l "kubernetes.io/service-name=$svc" -o wide >&2 || true
  return 1
}

wait_for_pod sre-svc app=web '.status.containerStatuses[0].ready == true'
wait_for_pod sre-svc app=notready '.status.containerStatuses[0].state.running != null and .status.containerStatuses[0].ready == false'
wait_for_slices web '[.items[].endpoints[]? | select(.conditions.ready == true)] | length >= 2'
wait_for_slices web-port '[.items[].endpoints[]?] | length >= 2'
wait_for_slices notready '[.items[].endpoints[]?] | length >= 1'
