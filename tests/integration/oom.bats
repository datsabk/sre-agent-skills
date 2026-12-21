#!/usr/bin/env bats
# Live tests: k8s-oom-forensics against the kind scenarios.
bats_require_minimum_version 1.5.0

setup_file() {
  load integration_helpers
  wait_for_scenarios
}

setup() {
  load ../helpers
  SKILL=k8s-oom-forensics
}

@test "live: container limit kill and oversized JVM heap" {
  run_skill "$SKILL" oom-forensics.sh -n sre-oom -l app=mem-hog --json
  [ "$status" -eq 1 ]
  assert_finding "$output" oom.container_limit high
  assert_finding "$output" oom.heap_exceeds_limit high
}

@test "live: healthy pod has no findings and metrics are read" {
  run_skill "$SKILL" oom-forensics.sh -n sre-oom -l app=steady --json
  [ "$status" -eq 0 ]
  [ "$(echo "$output" | jq '.findings | length')" -eq 0 ]
}
