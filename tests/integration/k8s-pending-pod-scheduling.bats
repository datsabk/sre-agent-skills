#!/usr/bin/env bats
# Live tests: k8s-pending-pod-scheduling against its kind scenario.
bats_require_minimum_version 1.5.0

setup_file() {
  load integration_helpers
  bash "$BATS_TEST_DIRNAME/../../scenarios/k8s-pending-pod-scheduling/wait.sh"
}

setup() {
  load ../helpers
  SKILL=k8s-pending-pod-scheduling
}

# has ID OBJECT -> the report in $output has that finding on that object.
has() { echo "$output" | jq -e --arg id "$1" --arg o "$2" '[.findings[] | select(.id == $id and .object == $o)] | length == 1' >/dev/null; }

@test "live: 64-CPU request is insufficient CPU, not the control-plane taint" {
  run_skill "$SKILL" pending-pods.sh -n sre-pending cpu-hog --json
  [ "$status" -eq 1 ]
  has pending.insufficient_resources pod/sre-pending/cpu-hog
  refute_finding "$output" pending.untolerated_taint
  echo "$output" | jq -e '[.findings[] | select(.id == "pending.insufficient_resources") | .evidence[] | select(test("node\\(s\\): Insufficient cpu"))] | length == 1'
}

@test "live: nodeSelector that matches no node" {
  run_skill "$SKILL" pending-pods.sh -n sre-pending no-match --json
  [ "$status" -eq 1 ]
  has pending.node_selector_mismatch pod/sre-pending/no-match
  echo "$output" | jq -e '[.findings[] | select(.id == "pending.node_selector_mismatch") | .evidence[] | select(contains("example.com/pool=does-not-exist: 0 node(s) match"))] | length == 1'
}

@test "live: claim for a missing StorageClass" {
  run_skill "$SKILL" pending-pods.sh -n sre-pending pvc-user --json
  [ "$status" -eq 1 ]
  has pending.storageclass_missing pod/sre-pending/pvc-user
}

@test "live: namespace scan finds all three Pending pods" {
  run_skill "$SKILL" pending-pods.sh -n sre-pending --json
  [ "$status" -eq 1 ]
  has pending.insufficient_resources pod/sre-pending/cpu-hog
  has pending.node_selector_mismatch pod/sre-pending/no-match
  has pending.storageclass_missing pod/sre-pending/pvc-user
}

@test "live: quota keeps two replicas from ever being created" {
  run_skill "$SKILL" pending-pods.sh -n sre-pending-quota --json
  [ "$status" -eq 1 ]
  has pending.quota_exceeded deployment/sre-pending-quota/quota-web
  echo "$output" | jq -e '[.findings[] | select(.id == "pending.quota_exceeded") | .evidence[] | select(contains("ResourceQuota pod-count: pods 1/1"))] | length == 1'
}

@test "live: --save-dir writes a sanitized capture that replays to the same findings" {
  dir="$BATS_TEST_TMPDIR/capture"
  run_skill "$SKILL" pending-pods.sh -n sre-pending --save-dir "$dir" --json
  [ "$status" -eq 1 ]
  live_ids=$(echo "$output" | jq -c '[.findings[].id] | sort')
  jq -e '.context == "redacted-context" and .synthetic == false' "$dir/meta.json"
  ! grep -q '"uid"' "$dir/pods.json"
  run_skill "$SKILL" pending-pods.sh --from-dir "$dir" --json
  [ "$status" -eq 1 ]
  [ "$(echo "$output" | jq -c '[.findings[].id] | sort')" = "$live_ids" ]
}
