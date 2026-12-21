#!/usr/bin/env bats
# Live tests: k8s-crashloop-triage against the kind scenarios.
bats_require_minimum_version 1.5.0

setup_file() {
  load integration_helpers
  wait_for_scenarios
}

setup() {
  load ../helpers
  SKILL=k8s-crashloop-triage
}

triage_live() { run_skill "$SKILL" crashloop-triage.sh -n sre-crashloop -l "app=$1" --json; }

@test "live: exit 127 is command not found" {
  triage_live cmd-not-found
  [ "$status" -eq 1 ]
  assert_finding "$output" crashloop.command_not_found
  echo "$output" | jq -e '[.findings[] | select(.id == "crashloop.command_not_found") | .excerpt] | .[0] | test("not found")'
}

@test "live: liveness probe kill" {
  triage_live liveness-fail
  [ "$status" -eq 1 ]
  assert_finding "$output" crashloop.liveness_kill
}

@test "live: exit 0 under restartPolicy Always" {
  triage_live exit-zero
  [ "$status" -eq 1 ]
  assert_finding "$output" crashloop.exit_zero
}

@test "live: image tag does not exist" {
  triage_live image-missing
  [ "$status" -eq 1 ]
  assert_finding "$output" crashloop.image_pull
  echo "$output" | jq -e '[.findings[] | select(.id == "crashloop.image_pull") | .title] | .[0] | test("does not exist")'
}

@test "live: missing ConfigMap" {
  triage_live config-missing
  [ "$status" -eq 1 ]
  assert_finding "$output" crashloop.config_error
}

@test "live: --save-dir writes a sanitized capture that replays to the same findings" {
  dir="$BATS_TEST_TMPDIR/capture"
  run_skill "$SKILL" crashloop-triage.sh -n sre-crashloop --save-dir "$dir" --json
  [ "$status" -eq 1 ]
  live_ids=$(echo "$output" | jq -c '[.findings[].id] | sort')
  jq -e '.context == "redacted-context" and .synthetic == false' "$dir/meta.json"
  ! grep -q '"uid"' "$dir/pods.json"
  run_skill "$SKILL" crashloop-triage.sh --from-dir "$dir" --json
  [ "$status" -eq 1 ]
  [ "$(echo "$output" | jq -c '[.findings[].id] | sort')" = "$live_ids" ]
}
