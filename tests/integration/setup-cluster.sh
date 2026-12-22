#!/usr/bin/env bash
# setup-cluster.sh - prepare the current kube context (a kind cluster) for the
# integration tests: install metrics-server and apply every scenario.
# Test harness only: this is not a skill script and is allowed to change state.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
METRICS_SERVER_VERSION="${METRICS_SERVER_VERSION:-v0.9.2}"

ctx=$(kubectl config current-context)
case "$ctx" in
  kind-*) ;;
  *)
    echo "refusing to modify context '$ctx': use a kind cluster (kind-*)" >&2
    exit 2
    ;;
esac

kubectl apply -f "https://github.com/kubernetes-sigs/metrics-server/releases/download/${METRICS_SERVER_VERSION}/components.yaml"
kubectl -n kube-system patch deployment metrics-server --type=json \
  -p='[{"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--kubelet-insecure-tls"}]'
kubectl -n kube-system rollout status deployment/metrics-server --timeout=180s
kubectl wait --for=condition=Available apiservice/v1beta1.metrics.k8s.io --timeout=180s

kubectl apply -f "$ROOT/rbac/sre-agent-readonly.yaml"

for f in "$ROOT"/scenarios/*/scenario.yaml; do
  [ -e "$f" ] || continue
  kubectl apply -f "$f"
done
for f in "$ROOT"/scenarios/*/compose.yaml; do
  [ -e "$f" ] || continue
  docker compose -f "$f" up -d --wait --wait-timeout 240
done
echo "cluster ready: $ctx"
