# Helpers for the live integration tests (sourced by tests/integration/*.bats
# and tools/dev/record.sh). Requires kubectl pointed at the kind cluster.
# shellcheck shell=bash

# wait_for_pod NS SELECTOR JQ_FILTER [TIMEOUT_SECONDS]
# Polls until JQ_FILTER is true for the first pod matching SELECTOR.
wait_for_pod() {
  local ns="$1" sel="$2" filter="$3" timeout="${4:-240}" waited=0
  while [ "$waited" -lt "$timeout" ]; do
    if kubectl get pods -n "$ns" -l "$sel" -o json 2>/dev/null |
      jq -e ".items[0] // {} | ($filter) == true" >/dev/null 2>&1; then
      return 0
    fi
    sleep 5
    waited=$((waited + 5))
  done
  echo "timed out after ${timeout}s waiting for $ns/$sel: $filter" >&2
  kubectl get pods -n "$ns" -l "$sel" -o wide >&2 || true
  return 1
}

# wait_for_metrics NS POD_PREFIX [TIMEOUT] -> poll until the metrics API reports the pod.
wait_for_metrics() {
  local ns="$1" prefix="$2" timeout="${3:-180}" waited=0
  while [ "$waited" -lt "$timeout" ]; do
    if kubectl get --raw "/apis/metrics.k8s.io/v1beta1/namespaces/$ns/pods" 2>/dev/null |
      jq -e --arg p "$prefix" '[.items[].metadata.name | startswith($p)] | any' >/dev/null 2>&1; then
      return 0
    fi
    sleep 5
    waited=$((waited + 5))
  done
  echo "timed out after ${timeout}s waiting for metrics of $ns/$prefix*" >&2
  return 1
}

# wait_for_scenarios -> block until every scenario reached its failure state.
wait_for_scenarios() {
  wait_for_pod sre-crashloop app=cmd-not-found '.status.containerStatuses[0].lastState.terminated.exitCode == 127'
  wait_for_pod sre-crashloop app=liveness-fail '.status.containerStatuses[0].lastState.terminated.exitCode == 137'
  wait_for_pod sre-crashloop app=exit-zero '(.status.containerStatuses[0].restartCount // 0) >= 1'
  wait_for_pod sre-crashloop app=image-missing '(.status.containerStatuses[0].state.waiting.reason // "") | test("ImagePullBackOff|ErrImagePull")'
  wait_for_pod sre-crashloop app=config-missing '.status.containerStatuses[0].state.waiting.reason == "CreateContainerConfigError"'
  wait_for_pod sre-oom app=mem-hog '.status.containerStatuses[0].lastState.terminated.reason == "OOMKilled"'
  wait_for_pod sre-oom app=steady '.status.containerStatuses[0].ready == true'
  wait_for_metrics sre-oom steady
}
