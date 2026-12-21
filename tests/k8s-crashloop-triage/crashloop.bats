#!/usr/bin/env bats
# Fixture-based tests for skills/k8s-crashloop-triage/scripts/crashloop-triage.sh
bats_require_minimum_version 1.5.0

setup() {
  load ../helpers
  SKILL=k8s-crashloop-triage
}

triage() { run_skill "$SKILL" crashloop-triage.sh --from-dir "$(fixture "$SKILL" "$1")" "${@:2}"; }

@test "healthy namespace: no findings, exit 0" {
  triage healthy --json
  [ "$status" -eq 0 ]
  [ "$(echo "$output" | jq '.findings | length')" -eq 0 ]
  assert_golden "$output" "$SKILL" healthy.json
}

@test "exit 127 is classified as command not found with the log line as evidence" {
  triage exit-127 --json
  [ "$status" -eq 1 ]
  assert_finding "$output" crashloop.command_not_found high
  echo "$output" | jq -e '.findings[0].excerpt | contains("start-server: not found")'
  echo "$output" | jq -e '.findings[0].object == "pod/shop/web-7c9d8b6f5-x2x9q container/app"'
  assert_golden "$output" "$SKILL" exit-127.json
}

@test "exit 127 Markdown report" {
  triage exit-127
  [ "$status" -eq 1 ]
  [[ "$output" == *"## CrashLoop triage"* ]]
  assert_golden "$output" "$SKILL" exit-127.md
}

@test "exit 137 with liveness probe failures is a liveness kill, not OOM" {
  triage liveness-kill --json
  [ "$status" -eq 1 ]
  assert_finding "$output" crashloop.liveness_kill high
  refute_finding "$output" crashloop.oom_killed
  refute_finding "$output" crashloop.sigkill
  echo "$output" | jq -e '[.findings[0].evidence[] | select(test("periodSeconds=10"))] | length == 1'
  assert_golden "$output" "$SKILL" liveness-kill.json
}

@test "ImagePullBackOff with a not-found event says the tag does not exist" {
  triage image-pull --json
  [ "$status" -eq 1 ]
  assert_finding "$output" crashloop.image_pull high
  echo "$output" | jq -e '.findings[0].title | test("does not exist")'
  assert_golden "$output" "$SKILL" image-pull.json
}

@test "CreateContainerConfigError names the missing ConfigMap" {
  triage config-missing --json
  [ "$status" -eq 1 ]
  assert_finding "$output" crashloop.config_error high
  echo "$output" | jq -e '.findings[0].title | contains("checkout-config")'
  assert_golden "$output" "$SKILL" config-missing.json
}

@test "exit 0 under restartPolicy Always is flagged" {
  triage exit-zero --json
  [ "$status" -eq 1 ]
  assert_finding "$output" crashloop.exit_zero medium
  echo "$output" | jq -e '[.findings[0].evidence[] | select(contains("fails during startup"))] | length == 0'
  assert_golden "$output" "$SKILL" exit-zero.json
}

@test "namespace scan: OOM routes to oom-forensics, init container error found, old restart is info" {
  triage namespace-scan --json
  [ "$status" -eq 1 ]
  assert_finding "$output" crashloop.oom_killed high
  echo "$output" | jq -e '[.findings[] | select(.id == "crashloop.oom_killed") | .route_to] == ["k8s-oom-forensics"]'
  assert_finding "$output" crashloop.app_error high
  echo "$output" | jq -e '[.findings[] | select(.id == "crashloop.app_error") | .object] == ["pod/shop/orders-8a9b0c1d2-zx12c init-container/wait-for-db"]'
  assert_finding "$output" crashloop.restarted_previously info
  echo "$output" | jq -e '.notes[0] | test("Scanned 3 pod")'
  assert_golden "$output" "$SKILL" namespace-scan.json
}

@test "usage errors exit 2" {
  run_skill "$SKILL" crashloop-triage.sh
  [ "$status" -eq 2 ]
  run_skill "$SKILL" crashloop-triage.sh -n shop --bogus
  [ "$status" -eq 2 ]
  run_skill "$SKILL" crashloop-triage.sh --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage: crashloop-triage.sh"* ]]
}
