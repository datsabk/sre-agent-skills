#!/usr/bin/env bats
# Fixture-based tests for skills/k8s-oom-forensics/scripts/oom-forensics.sh
bats_require_minimum_version 1.5.0

setup() {
  load ../helpers
  SKILL=k8s-oom-forensics
}

forensics() { run_skill "$SKILL" oom-forensics.sh --from-dir "$(fixture "$SKILL" "$1")" "${@:2}"; }

@test "container memory-limit kill with an oversized JVM heap" {
  forensics container-limit --json
  [ "$status" -eq 1 ]
  assert_finding "$output" oom.container_limit high
  assert_finding "$output" oom.heap_exceeds_limit high
  refute_finding "$output" oom.near_limit
  echo "$output" | jq -e '[.findings[] | select(.id == "oom.container_limit") | .evidence[] | select(contains("94% of the limit"))] | length == 1'
  echo "$output" | jq -e '[.findings[] | select(.id == "oom.container_limit") | .next_steps[] | select(contains("kubectl set resources deployment/payments-api -n shop -c app --limits=memory=384Mi"))] | length == 1'
  assert_golden "$output" "$SKILL" container-limit.json
}

@test "container-limit Markdown report" {
  forensics container-limit
  [ "$status" -eq 1 ]
  [[ "$output" == *"## OOM forensics"* ]]
  assert_golden "$output" "$SKILL" container-limit.md
}

@test "node-pressure eviction is not a container OOM kill" {
  forensics evicted --json
  [ "$status" -eq 1 ]
  assert_finding "$output" oom.evicted_memory_pressure high
  echo "$output" | jq -e '[.findings[] | select(.id == "oom.evicted_memory_pressure") | .route_to] == ["k8s-node-pressure"]'
  echo "$output" | jq -e '[.findings[] | select(.id == "oom.evicted_memory_pressure") | .evidence[] | select(contains("1.7Gi"))] | length == 1'
  assert_finding "$output" oom.node_memory_pressure high
  assert_finding "$output" oom.system_oom medium
  refute_finding "$output" oom.container_limit
  refute_finding "$output" oom.not_oom_137
  assert_golden "$output" "$SKILL" evicted.json
}

@test "exit 137 without OOMKilled routes to crashloop triage" {
  forensics not-oom-137 --json
  [ "$status" -eq 1 ]
  assert_finding "$output" oom.not_oom_137 medium
  echo "$output" | jq -e '.findings[0].route_to == "k8s-crashloop-triage"'
  echo "$output" | jq -e '[.notes[] | select(contains("Metrics API data was not available"))] | length == 1'
  assert_golden "$output" "$SKILL" not-oom-137.json
}

@test "near-limit usage, a low request and node overcommit are flagged before any kill" {
  forensics near-limit --json
  [ "$status" -eq 1 ]
  assert_finding "$output" oom.near_limit medium
  assert_finding "$output" oom.request_below_usage low
  assert_finding "$output" oom.node_overcommitted medium
  echo "$output" | jq -e '[.findings[] | select(.id == "oom.node_overcommitted") | .title] | .[0] | contains("162%")'
  assert_golden "$output" "$SKILL" near-limit.json
}

@test "healthy pod: no findings, exit 0" {
  forensics healthy --json
  [ "$status" -eq 0 ]
  [ "$(echo "$output" | jq '.findings | length')" -eq 0 ]
  echo "$output" | jq -e '[.notes[] | select(contains("No OOM kills"))] | length == 1'
  assert_golden "$output" "$SKILL" healthy.json
}

@test "OOM kill without limits on a BestEffort pod" {
  forensics no-limit-oom --json
  [ "$status" -eq 1 ]
  assert_finding "$output" oom.no_limit_kill high
  assert_finding "$output" oom.besteffort medium
  assert_golden "$output" "$SKILL" no-limit-oom.json
}

@test "usage errors exit 2" {
  run_skill "$SKILL" oom-forensics.sh
  [ "$status" -eq 2 ]
  run_skill "$SKILL" oom-forensics.sh --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage: oom-forensics.sh"* ]]
}
