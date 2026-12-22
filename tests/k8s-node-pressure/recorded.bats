#!/usr/bin/env bats
# Replays a capture of the healthy kind cluster recorded by the record-fixtures
# workflow (scenarios/k8s-node-pressure/record.args).
bats_require_minimum_version 1.5.0

setup() {
  load ../helpers
  SKILL=k8s-node-pressure
  DIR="$(fixture "$SKILL" recorded-cluster)"
  [ -d "$DIR" ] || skip "no recorded fixture yet (run the record-fixtures workflow)"
}

@test "recorded kind cluster: no high or critical findings, control-plane taint not reported" {
  run_skill "$SKILL" node-pressure.sh --from-dir "$DIR" --json
  [ "$status" -le 1 ]
  echo "$output" | jq -e '[.findings[] | select(.severity == "high" or .severity == "critical")] | length == 0'
  echo "$output" | jq -e '[.findings[] | select(.evidence | join(" ") | contains("node-role.kubernetes.io/control-plane"))] | length == 0'
  echo "$output" | jq -e '[.notes[] | select(contains("node-role.kubernetes.io/control-plane:NoSchedule"))] | length == 1'
  echo "$output" | jq -e '[.notes[] | select(startswith("API server v"))] | length == 1'
  jq -e '.synthetic == false' "$DIR/meta.json"
  assert_golden "$output" "$SKILL" recorded-cluster.json
}
