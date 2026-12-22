#!/usr/bin/env bats
# Live tests: otel-collector-debugging against the docker compose scenario
# (collector exporting to an unreachable endpoint while telemetrygen sends traces).
bats_require_minimum_version 1.5.0

setup_file() {
  load integration_helpers
  bash "$BATS_TEST_DIRNAME/../../scenarios/otel-collector-debugging/wait.sh"
}

setup() {
  load ../helpers
  SKILL=otel-collector-debugging
}

@test "live: otelcol-health reports export failures" {
  run_skill "$SKILL" otelcol-health.sh --metrics-url http://localhost:8888/metrics --interval 10s --json
  [ "$status" -eq 1 ]
  echo "$output" | jq -e '[.findings[].id] | any(. == "otel.exporter_send_failed" or . == "otel.exporter_enqueue_failed")'
  echo "$output" | jq -e '[.findings[] | select(.id == "otel.exporter_send_failed" or .id == "otel.exporter_enqueue_failed") | .object] | any(startswith("exporter/otlp/blackhole"))'
  echo "$output" | jq -e '.notes | any(startswith("Received traces: accepted +"))'
}

@test "live: --save-dir capture of the health check replays to the same findings" {
  dir="$BATS_TEST_TMPDIR/capture"
  run_skill "$SKILL" otelcol-health.sh --metrics-url http://localhost:8888/metrics --interval 5s --save-dir "$dir" --json
  [ "$status" -eq 1 ]
  jq -e 'type == "string" and contains("otelcol_")' "$dir/metrics_second.json"
  run_skill "$SKILL" otelcol-health.sh --from-dir "$dir" --json
  [ "$status" -eq 1 ]
  echo "$output" | jq -e '[.findings[].id] | any(. == "otel.exporter_send_failed" or . == "otel.exporter_enqueue_failed")'
}

@test "live: otelcol-lint reports the planted problems in the scenario config" {
  command -v yq >/dev/null 2>&1 || skip "yq (mikefarah v4) is not installed"
  run_skill "$SKILL" otelcol-lint.sh "$REPO_ROOT/scenarios/otel-collector-debugging/otelcol-config.yaml" --json
  [ "$status" -eq 1 ]
  for id in otel.memory_limiter_not_first otel.tls_insecure_remote otel.extension_not_enabled otel.unused_component otel.bind_all_interfaces; do
    assert_finding "$output" "$id"
  done
  refute_finding "$output" otel.validate_failed
}
