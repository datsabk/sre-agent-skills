#!/usr/bin/env bats
# Live tests: k8s-node-pressure against the healthy kind cluster. kind cannot
# create real node pressure and the cluster is shared, so these tests check
# that a healthy cluster is reported as healthy (pressure cases are covered by
# the synthetic fixtures in tests/k8s-node-pressure/).
bats_require_minimum_version 1.5.0

setup_file() {
  load integration_helpers
  bash "$BATS_TEST_DIRNAME/../../scenarios/k8s-node-pressure/wait.sh"
}

setup() {
  load ../helpers
  SKILL=k8s-node-pressure
}

@test "live: healthy kind cluster has no high or critical findings" {
  run_skill "$SKILL" node-pressure.sh --json
  [ "$status" -le 1 ]
  echo "$output" | jq -e '[.findings[] | select(.severity == "high" or .severity == "critical")] | length == 0'
  echo "$output" | jq -e '.scope == "all nodes"'
  echo "$output" | jq -e '[.notes[] | select(startswith("Analyzed 3 node(s): 3 Ready, 0 NotReady or Unknown, 0 cordoned."))] | length == 1'
  for n in sre-agent-skills-control-plane sre-agent-skills-worker sre-agent-skills-worker2; do
    echo "$output" | jq -e --arg n "$n" '[.notes[] | select(startswith("node/\($n): Ready"))] | length == 1'
  done
}

@test "live: the control-plane taint is not reported as a problem" {
  run_skill "$SKILL" node-pressure.sh sre-agent-skills-control-plane --json
  [ "$status" -le 1 ]
  echo "$output" | jq -e '.scope == "node sre-agent-skills-control-plane"'
  echo "$output" | jq -e '[.findings[] | select(.severity != "info")] | length == 0'
  echo "$output" | jq -e '[.notes[] | select(contains("node-role.kubernetes.io/control-plane:NoSchedule on sre-agent-skills-control-plane is expected"))] | length == 1'
}

@test "live: versions and node metrics are read; kubelets match the API server" {
  run_skill "$SKILL" node-pressure.sh --json
  [ "$status" -le 1 ]
  refute_finding "$output" node.kubelet_version_skew
  refute_finding "$output" node.kube_proxy_version_skew
  echo "$output" | jq -e '[.notes[] | select(startswith("API server v") and contains("(3 node(s))"))] | length == 1'
  echo "$output" | jq -e '[.notes[] | select(contains("were not available"))] | length == 0'
  echo "$output" | jq -e '[.notes[] | select(startswith("node/sre-agent-skills-worker:") and contains(", usage "))] | length == 1'
}

@test "live: an unknown node is an access error (exit 2)" {
  run_skill "$SKILL" node-pressure.sh no-such-node --json
  [ "$status" -eq 2 ]
}

@test "live: --save-dir writes a sanitized capture that replays to the same findings" {
  dir="$BATS_TEST_TMPDIR/capture"
  run_skill "$SKILL" node-pressure.sh --save-dir "$dir" --json
  [ "$status" -le 1 ]
  live_ids=$(echo "$output" | jq -c '[.findings[] | "\(.id) \(.object)"] | sort')
  jq -e '.context == "redacted-context" and .synthetic == false' "$dir/meta.json"
  if grep -q '"uid"' "$dir/nodes.json"; then return 1; fi
  run_skill "$SKILL" node-pressure.sh --from-dir "$dir" --json
  [ "$status" -le 1 ]
  [ "$(echo "$output" | jq -c '[.findings[] | "\(.id) \(.object)"] | sort')" = "$live_ids" ]
}

@test "live: works under the read-only identity without data gaps" {
  local token server ca kc="$BATS_TEST_TMPDIR/ro.kubeconfig"
  token=$(kubectl -n sre-agent create token sre-agent --duration=10m)
  server=$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}')
  ca=$(kubectl config view --minify --raw -o jsonpath='{.clusters[0].cluster.certificate-authority-data}')
  printf '%s' "$ca" | base64 -d >"$BATS_TEST_TMPDIR/ca.crt" 2>/dev/null || printf '%s' "$ca" | base64 -D >"$BATS_TEST_TMPDIR/ca.crt"
  KUBECONFIG="$kc" kubectl config set-cluster kind-ro --server="$server" --certificate-authority="$BATS_TEST_TMPDIR/ca.crt" --embed-certs=true >/dev/null
  KUBECONFIG="$kc" kubectl config set-credentials sre-agent-ro --token="$token" >/dev/null
  KUBECONFIG="$kc" kubectl config set-context sre-agent-ro --cluster=kind-ro --user=sre-agent-ro >/dev/null
  KUBECONFIG="$kc" kubectl config use-context sre-agent-ro >/dev/null
  export KUBECONFIG="$kc"
  run_skill "$SKILL" node-pressure.sh --json
  [ "$status" -le 1 ]
  echo "$output" | jq -e '[.findings[] | select(.severity == "high" or .severity == "critical")] | length == 0'
  [ "$(echo "$output" | jq '.gaps | length')" -eq 0 ] || { echo "$output" | jq '.gaps'; return 1; }
}
