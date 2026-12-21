#!/usr/bin/env bats
# Replays a capture recorded from the kind scenarios (record-fixtures workflow).
bats_require_minimum_version 1.5.0

setup() {
  load ../helpers
  SKILL=k8s-oom-forensics
  DIR="$(fixture "$SKILL" recorded-namespace)"
  [ -d "$DIR" ] || skip "no recorded fixture yet (run the record-fixtures workflow)"
}

@test "recorded kind namespace: limit kill and oversized heap on mem-hog, steady is clean" {
  run_skill "$SKILL" oom-forensics.sh --from-dir "$DIR" --json
  [ "$status" -eq 1 ]
  assert_finding "$output" oom.container_limit high
  assert_finding "$output" oom.heap_exceeds_limit high
  [ "$(echo "$output" | jq '[.findings[] | select(.object | contains("steady"))] | length')" -eq 0 ]
  jq -e '.synthetic == false' "$DIR/meta.json"
  assert_golden "$output" "$SKILL" recorded-namespace.json
}
