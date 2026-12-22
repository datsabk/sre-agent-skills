#!/usr/bin/env bats
# Replays captures recorded from the compose scenario (record-fixtures workflow).
bats_require_minimum_version 1.5.0

setup() {
  load ../helpers
  SKILL=otel-collector-debugging
}

@test "recorded scenario: health check reports export failures" {
  dir="$(fixture "$SKILL" recorded-health)"
  [ -d "$dir" ] || skip "no recorded fixture yet (run the record-fixtures workflow)"
  run_skill "$SKILL" otelcol-health.sh --from-dir "$dir" --json
  [ "$status" -eq 1 ]
  echo "$output" | jq -e '[.findings[].id] | any(. == "otel.exporter_send_failed" or . == "otel.exporter_enqueue_failed")'
  jq -e '.synthetic == false' "$dir/meta.json"
}

@test "recorded scenario: lint reports the planted problems" {
  dir="$(fixture "$SKILL" recorded-lint)"
  [ -d "$dir" ] || skip "no recorded fixture yet (run the record-fixtures workflow)"
  run_skill "$SKILL" otelcol-lint.sh --from-dir "$dir" --json
  [ "$status" -eq 1 ]
  for id in otel.memory_limiter_not_first otel.tls_insecure_remote otel.extension_not_enabled otel.unused_component; do
    assert_finding "$output" "$id"
  done
}
