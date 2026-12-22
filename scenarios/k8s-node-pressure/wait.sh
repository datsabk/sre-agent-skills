#!/usr/bin/env bash
# wait.sh - block until the k8s-node-pressure tests can run. This scenario adds
# no manifests (kind cannot create real node pressure, and the shared cluster
# must never be tainted, cordoned or drained): it waits until every node is
# Ready and reported by the metrics API.
set -euo pipefail

kubectl wait --for=condition=Ready nodes --all --timeout=240s >/dev/null

node_metrics_count() {
  kubectl get --raw /apis/metrics.k8s.io/v1beta1/nodes 2>/dev/null | jq -r '.items | length' 2>/dev/null || true
}

want=$(kubectl get nodes -o json | jq -r '.items | length')
waited=0
while :; do
  have=$(node_metrics_count)
  if [ "${have:-0}" -ge "$want" ]; then exit 0; fi
  if [ "$waited" -ge 180 ]; then
    echo "timed out after ${waited}s waiting for metrics of all $want nodes (have ${have:-0})" >&2
    exit 1
  fi
  sleep 5
  waited=$((waited + 5))
done
