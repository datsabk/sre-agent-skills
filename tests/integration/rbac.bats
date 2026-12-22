#!/usr/bin/env bats
# Live tests: the read-only identity in rbac/ cannot change state or read
# Secrets, and the skills work under it.
bats_require_minimum_version 1.5.0

setup_file() {
  load integration_helpers
  wait_for_scenarios
  local token server ca
  token=$(kubectl -n sre-agent create token sre-agent --duration=1h)
  server=$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}')
  ca=$(kubectl config view --minify --raw -o jsonpath='{.clusters[0].cluster.certificate-authority-data}')
  RO_KUBECONFIG="$BATS_FILE_TMPDIR/ro.kubeconfig"
  printf '%s' "$ca" | base64 -d >"$BATS_FILE_TMPDIR/ca.crt" 2>/dev/null || printf '%s' "$ca" | base64 -D >"$BATS_FILE_TMPDIR/ca.crt"
  KUBECONFIG="$RO_KUBECONFIG" kubectl config set-cluster kind-ro --server="$server" --certificate-authority="$BATS_FILE_TMPDIR/ca.crt" --embed-certs=true >/dev/null
  KUBECONFIG="$RO_KUBECONFIG" kubectl config set-credentials sre-agent-ro --token="$token" >/dev/null
  KUBECONFIG="$RO_KUBECONFIG" kubectl config set-context sre-agent-ro --cluster=kind-ro --user=sre-agent-ro >/dev/null
  KUBECONFIG="$RO_KUBECONFIG" kubectl config use-context sre-agent-ro >/dev/null
  export RO_KUBECONFIG
}

setup() {
  load ../helpers
  export KUBECONFIG="$RO_KUBECONFIG"
}

# stderr is kept out of $output: kubectl warns "resource 'nodes' is not namespace
# scoped" there for cluster-scoped resources. Subresources need --subresource:
# "nodes/proxy" would mean the node named "proxy".
can_i() { run --separate-stderr kubectl auth can-i "$@"; }

@test "read-only identity is denied writes, exec, proxies and Secrets" {
  for args in "get secrets -A" "list secrets -n sre-crashloop" "create pods --subresource=exec -n sre-crashloop" "get nodes --subresource=proxy" \
    "delete pods -n sre-crashloop" "patch deployments -n sre-crashloop" "create serviceaccounts --subresource=token -n sre-agent" "impersonate users"; do
    # shellcheck disable=SC2086
    can_i $args
    [ "$output" = "no" ] || { echo "allowed: $args -> $output"; return 1; }
  done
}

@test "read-only identity can read what the skills need" {
  for args in "list pods -A" "get pods --subresource=log -n sre-crashloop" "list events -n default" "list nodes" "list pods.metrics.k8s.io -n sre-oom"; do
    # shellcheck disable=SC2086
    can_i $args
    [ "$output" = "yes" ] || { echo "denied: $args -> $output"; return 1; }
  done
}

@test "crashloop triage works under the read-only identity" {
  run_skill k8s-crashloop-triage crashloop-triage.sh -n sre-crashloop -l app=cmd-not-found --json
  [ "$status" -eq 1 ]
  assert_finding "$output" crashloop.command_not_found
  [ "$(echo "$output" | jq '.gaps | length')" -eq 0 ]
}

@test "oom forensics works under the read-only identity without data gaps" {
  run_skill k8s-oom-forensics oom-forensics.sh -n sre-oom -l app=mem-hog --json
  [ "$status" -eq 1 ]
  assert_finding "$output" oom.container_limit
  [ "$(echo "$output" | jq '.gaps | length')" -eq 0 ]
}
