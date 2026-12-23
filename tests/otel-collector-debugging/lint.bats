#!/usr/bin/env bats
# Fixture-based tests for skills/otel-collector-debugging/scripts/otelcol-lint.sh
bats_require_minimum_version 1.5.0

setup() {
  load ../helpers
  SKILL=otel-collector-debugging
}

lint() { run_skill "$SKILL" otelcol-lint.sh --from-dir "$(fixture "$SKILL" "lint-$1")" "${@:2}"; }

@test "lint: a well-configured gateway has no findings, exit 0" {
  lint healthy --json
  [ "$status" -eq 0 ]
  [ "$(echo "$output" | jq '.findings | length')" -eq 0 ]
  echo "$output" | jq -e '.notes[0] | contains("traces [otlp] -> [memory_limiter, k8s_attributes] -> [otlp_grpc/backend]")'
  assert_golden "$output" "$SKILL" lint-healthy.json
}

@test "lint: the scenario config reports every planted problem" {
  lint scenario --json
  [ "$status" -eq 1 ]
  assert_finding "$output" otel.memory_limiter_not_first medium
  assert_finding "$output" otel.tls_insecure_remote high
  assert_finding "$output" otel.extension_not_enabled medium
  assert_finding "$output" otel.unused_component medium
  assert_finding "$output" otel.bind_all_interfaces low
  assert_finding "$output" otel.deprecated_component low
  assert_finding "$output" otel.deprecated_alias info
  echo "$output" | jq -e '[.findings[] | select(.id == "otel.tls_insecure_remote") | .evidence[]] | any(contains("blackhole.invalid:4317"))'
  echo "$output" | jq -e '[.findings[] | select(.id == "otel.deprecated_alias") | .title] == ["Exporter type otlp is a deprecated alias of otlp_grpc"]'
  assert_golden "$output" "$SKILL" lint-scenario.json
}

@test "lint: scenario Markdown report" {
  lint scenario
  [ "$status" -eq 1 ]
  [[ "$output" == *"## OpenTelemetry Collector config lint"* ]]
  assert_golden "$output" "$SKILL" lint-scenario.md
}

@test "lint: wiring errors, unsupported signals and removed components are critical" {
  lint broken --json
  [ "$status" -eq 1 ]
  assert_finding "$output" otel.pipeline_invalid critical
  assert_finding "$output" otel.undefined_component critical
  assert_finding "$output" otel.connector_unpaired critical
  assert_finding "$output" otel.unsupported_signal critical
  assert_finding "$output" otel.removed_component critical
  assert_finding "$output" otel.memory_limiter_missing medium
  assert_finding "$output" otel.no_batching medium
  assert_finding "$output" otel.exporter_no_queue medium
  assert_finding "$output" otel.exporter_no_retry medium
  assert_finding "$output" otel.tls_skip_verify medium
  assert_finding "$output" otel.debug_detailed medium
  assert_finding "$output" otel.telemetry_address_ignored medium
  echo "$output" | jq -e '[.findings[] | select(.id == "otel.unsupported_signal") | .object] == ["receiver/prometheus"]'
  echo "$output" | jq -e '[.findings[] | select(.id == "otel.undefined_component") | .evidence[0]] | sort == ["Undefined: pprof", "Undefined: processor batch"]'
  echo "$output" | jq -e '[.findings[] | select(.id == "otel.removed_component") | .evidence[]] | any(contains("debug"))'
  assert_golden "$output" "$SKILL" lint-broken.json
}

@test "lint: tail sampling behind 3 replicas without trace-aware load balancing" {
  lint tail-sampling --json
  [ "$status" -eq 1 ]
  assert_finding "$output" otel.tail_sampling_no_lb high
  assert_finding "$output" otel.double_batching low
  assert_finding "$output" otel.receiver_default_localhost low
  assert_finding "$output" otel.telemetry_metrics_disabled low
  assert_finding "$output" otel.tls_insecure_remote medium
  echo "$output" | jq -e '[.findings[] | select(.id == "otel.tail_sampling_no_lb") | .evidence[]] | any(. == "Replicas: 3")'
  assert_golden "$output" "$SKILL" lint-tail-sampling.json
}

@test "lint: --replicas 1 makes the tail sampling check informational" {
  lint tail-sampling --json --replicas 1
  [ "$status" -eq 1 ]
  assert_finding "$output" otel.tail_sampling_no_lb info
}

@test "lint: OpenTelemetryCollector resource with an unsupported connector pair" {
  lint operator-cr --json
  [ "$status" -eq 1 ]
  assert_finding "$output" otel.unsupported_signal critical
  echo "$output" | jq -e '[.findings[] | select(.id == "otel.unsupported_signal") | .object] == ["connector/span_metrics"]'
  assert_finding "$output" otel.tls_insecure_remote medium
  assert_golden "$output" "$SKILL" lint-operator-cr.json
}

@test "lint: a failing upstream validate is critical and shows its output" {
  lint validate-failed --json
  [ "$status" -eq 1 ]
  assert_finding "$output" otel.validate_failed critical
  echo "$output" | jq -e '.findings[0].excerpt | contains("unsupported compression type")'
  assert_golden "$output" "$SKILL" lint-validate-failed.json
}

@test "lint: a file that is not a collector config" {
  lint not-config --json
  [ "$status" -eq 1 ]
  assert_finding "$output" otel.not_a_collector_config high
}

@test "lint: live mode masks credentials and reads YAML" {
  command -v yq >/dev/null 2>&1 || skip "yq is not installed"
  dir="$BATS_TEST_TMPDIR/save"
  cfg="$BATS_TEST_TMPDIR/collector.yaml"
  printf 'receivers:\n  otlp:\n    protocols:\n      grpc:\n        endpoint: 127.0.0.1:4317\nexporters:\n  otlp_http:\n    endpoint: https://user:hunter2@ingest.example.com\n    headers:\n      x-api-key: abc123\nservice:\n  pipelines:\n    logs:\n      receivers: [otlp]\n      exporters: [otlp_http]\n' >"$cfg"
  run_skill "$SKILL" otelcol-lint.sh "$cfg" --no-validate --save-dir "$dir" --json
  [ "$status" -eq 1 ]
  assert_finding "$output" otel.no_batching
  ! grep -q 'hunter2\|abc123' "$dir/configs.json"
  [[ "$output" != *hunter2* ]]
  jq -e '.synthetic == false' "$dir/meta.json"
}

@test "lint: usage errors exit 2" {
  run_skill "$SKILL" otelcol-lint.sh
  [ "$status" -eq 2 ]
  run_skill "$SKILL" otelcol-lint.sh config.yaml --bogus
  [ "$status" -eq 2 ]
  run_skill "$SKILL" otelcol-lint.sh config.yaml --replicas zero
  [ "$status" -eq 2 ]
  run_skill "$SKILL" otelcol-lint.sh -n shop config.yaml
  [ "$status" -eq 2 ]
  run_skill "$SKILL" otelcol-lint.sh "$BATS_TEST_TMPDIR/missing.yaml"
  [ "$status" -eq 2 ]
  run_skill "$SKILL" otelcol-lint.sh --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage: otelcol-lint.sh"* ]]
}
