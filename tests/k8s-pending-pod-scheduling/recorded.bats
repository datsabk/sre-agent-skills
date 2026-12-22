#!/usr/bin/env bats
# Replays captures recorded from the kind scenario (record-fixtures workflow).
bats_require_minimum_version 1.5.0

setup() {
  load ../helpers
  SKILL=k8s-pending-pod-scheduling
}

@test "recorded kind namespace: cpu, selector and StorageClass problems are classified" {
  DIR="$(fixture "$SKILL" recorded-namespace)"
  [ -d "$DIR" ] || skip "no recorded fixture yet (run the record-fixtures workflow)"
  run_skill "$SKILL" pending-pods.sh --from-dir "$DIR" --json
  [ "$status" -eq 1 ]
  for id in pending.insufficient_resources pending.node_selector_mismatch pending.storageclass_missing; do
    assert_finding "$output" "$id"
  done
  jq -e '.synthetic == false' "$DIR/meta.json"
  assert_golden "$output" "$SKILL" recorded-namespace.json
}

@test "recorded kind quota namespace: replicas never created" {
  DIR="$(fixture "$SKILL" recorded-quota)"
  [ -d "$DIR" ] || skip "no recorded fixture yet (run the record-fixtures workflow)"
  run_skill "$SKILL" pending-pods.sh --from-dir "$DIR" --json
  [ "$status" -eq 1 ]
  assert_finding "$output" pending.quota_exceeded high
  assert_golden "$output" "$SKILL" recorded-quota.json
}
