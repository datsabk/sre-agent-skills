#!/usr/bin/env bats
# Live tests: k8s-rbac-audit against the sre-rbac scenario. Other scenarios share
# the cluster, so assertions select the sre-rbac subjects instead of exact output.
bats_require_minimum_version 1.5.0

setup_file() {
  load integration_helpers
  bash "$BATS_TEST_DIRNAME/../../scenarios/k8s-rbac-audit/wait.sh"
}

setup() {
  load ../helpers
  SKILL=k8s-rbac-audit
}

# has JSON ID OBJECT -> the report has finding ID for OBJECT
has() {
  printf '%s' "$1" | jq -e --arg id "$2" --arg o "$3" '[.findings[] | select(.id == $id and .object == $o)] | length == 1' >/dev/null || {
    echo "missing $2 for $3; got:" >&2
    printf '%s' "$1" | jq -c '[.findings[] | {id, object}]' >&2
    return 1
  }
}

@test "live: every sre-rbac finding" {
  run_skill "$SKILL" rbac-audit.sh -n sre-rbac --json
  [ "$status" -eq 1 ]
  has "$output" rbac.cluster_admin serviceaccount/sre-rbac/deployer
  has "$output" rbac.wildcard serviceaccount/sre-rbac/ops
  has "$output" rbac.escalation_verbs serviceaccount/sre-rbac/ops
  has "$output" rbac.secrets_read serviceaccount/sre-rbac/reader
  has "$output" rbac.dangling_subject rolebinding/sre-rbac/ghost
  has "$output" rbac.pod_privileged_token pod/sre-rbac/uses-deployer
  echo "$output" | jq -e '[.findings[] | select(.id == "rbac.cluster_admin" and .object == "serviceaccount/sre-rbac/deployer") | .severity] == ["critical"]'
  echo "$output" | jq -e '[.findings[] | select(.object == "pod/sre-rbac/uses-deployer") | .evidence[] | select(test("kube-api-access-"))] | length == 1'
  [ "$(echo "$output" | jq '.gaps | length')" -eq 0 ]
}

@test "live: the whole-cluster audit also finds the sre-rbac subjects" {
  run_skill "$SKILL" rbac-audit.sh --json
  [ "$status" -eq 1 ]
  has "$output" rbac.cluster_admin serviceaccount/sre-rbac/deployer
  has "$output" rbac.dangling_subject rolebinding/sre-rbac/ghost
}

@test "live: who-can get secrets -n sre-rbac lists reader and deployer" {
  run_skill "$SKILL" rbac-audit.sh --who-can get secrets -n sre-rbac --json
  [ "$status" -eq 0 ]
  for o in serviceaccount/sre-rbac/reader serviceaccount/sre-rbac/deployer serviceaccount/sre-rbac/ops serviceaccount/sre-rbac/ghost; do
    has "$output" rbac.who_can "$o"
  done
}

@test "live: --subject shows what ops is granted" {
  run_skill "$SKILL" rbac-audit.sh --subject ServiceAccount:ops:sre-rbac --json
  [ "$status" -eq 1 ]
  has "$output" rbac.subject_permissions serviceaccount/sre-rbac/ops
  echo "$output" | jq -e '[.findings[] | select(.id == "rbac.subject_permissions") | .evidence[] | select(contains("Role everything"))] | length == 1'
}

@test "live: --save-dir writes a sanitized capture that replays to the same findings" {
  dir="$BATS_TEST_TMPDIR/capture"
  run_skill "$SKILL" rbac-audit.sh -n sre-rbac --save-dir "$dir" --json
  [ "$status" -eq 1 ]
  live_ids=$(echo "$output" | jq -c '[.findings[] | "\(.id) \(.object)"] | sort')
  jq -e '.context == "redacted-context" and .synthetic == false' "$dir/meta.json"
  [ "$(grep -c '"uid"' "$dir/pods.json" || true)" -eq 0 ]
  run_skill "$SKILL" rbac-audit.sh -n sre-rbac --from-dir "$dir" --json
  [ "$status" -eq 1 ]
  [ "$(echo "$output" | jq -c '[.findings[] | "\(.id) \(.object)"] | sort')" = "$live_ids" ]
}

@test "live: the audit works under the read-only identity without data gaps" {
  local token server ca kc
  token=$(kubectl -n sre-agent create token sre-agent --duration=1h)
  server=$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}')
  ca=$(kubectl config view --minify --raw -o jsonpath='{.clusters[0].cluster.certificate-authority-data}')
  kc="$BATS_TEST_TMPDIR/ro.kubeconfig"
  printf '%s' "$ca" | base64 -d >"$BATS_TEST_TMPDIR/ca.crt" 2>/dev/null || printf '%s' "$ca" | base64 -D >"$BATS_TEST_TMPDIR/ca.crt"
  KUBECONFIG="$kc" kubectl config set-cluster kind-ro --server="$server" --certificate-authority="$BATS_TEST_TMPDIR/ca.crt" --embed-certs=true >/dev/null
  KUBECONFIG="$kc" kubectl config set-credentials sre-agent-ro --token="$token" >/dev/null
  KUBECONFIG="$kc" kubectl config set-context sre-agent-ro --cluster=kind-ro --user=sre-agent-ro >/dev/null
  KUBECONFIG="$kc" kubectl config use-context sre-agent-ro >/dev/null
  export KUBECONFIG="$kc"
  run_skill "$SKILL" rbac-audit.sh -n sre-rbac --json
  [ "$status" -eq 1 ]
  has "$output" rbac.cluster_admin serviceaccount/sre-rbac/deployer
  has "$output" rbac.pod_privileged_token pod/sre-rbac/uses-deployer
  [ "$(echo "$output" | jq '.gaps | length')" -eq 0 ]
}
