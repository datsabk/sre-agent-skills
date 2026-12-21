#!/usr/bin/env bats
# Replays a capture recorded from the kind scenarios (record-fixtures workflow).
bats_require_minimum_version 1.5.0

setup() {
  load ../helpers
  SKILL=k8s-crashloop-triage
  DIR="$(fixture "$SKILL" recorded-namespace)"
  [ -d "$DIR" ] || skip "no recorded fixture yet (run the record-fixtures workflow)"
}

@test "recorded kind namespace: every scenario is classified" {
  run_skill "$SKILL" crashloop-triage.sh --from-dir "$DIR" --json
  [ "$status" -eq 1 ]
  for id in crashloop.command_not_found crashloop.liveness_kill crashloop.exit_zero crashloop.image_pull crashloop.config_error; do
    assert_finding "$output" "$id"
  done
  echo "$output" | jq -e '[.findings[].excerpt // "" | select(contains("unable to retrieve"))] | length == 0'
  jq -e '.synthetic == false' "$DIR/meta.json"
  assert_golden "$output" "$SKILL" recorded-namespace.json
}

@test "recorded kind namespace: Markdown report" {
  run_skill "$SKILL" crashloop-triage.sh --from-dir "$DIR"
  [ "$status" -eq 1 ]
  assert_golden "$output" "$SKILL" recorded-namespace.md
}
