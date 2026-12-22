#!/usr/bin/env bats
# Fixture-based tests for skills/otel-collector-debugging/scripts/otelcol-health.sh
bats_require_minimum_version 1.5.0

setup() {
  load ../helpers
  SKILL=otel-collector-debugging
}

health() { run_skill "$SKILL" otelcol-health.sh --from-dir "$(fixture "$SKILL" "health-$1")" "${@:2}"; }

@test "health: a collector that delivers everything has no findings, exit 0" {
  health healthy --json
  [ "$status" -eq 0 ]
  [ "$(echo "$output" | jq '.findings | length')" -eq 0 ]
  echo "$output" | jq -e '.notes | any(. == "Exported by otlp_grpc/backend (metrics): sent +9000, send_failed +0, enqueue_failed +0, queue 1/1000")'
  assert_golden "$output" "$SKILL" health-healthy.json
}

@test "health: unreachable backend with a full queue (_total metric names)" {
  health export-failing --json
  [ "$status" -eq 1 ]
  assert_finding "$output" otel.exporter_enqueue_failed critical
  assert_finding "$output" otel.exporter_send_failed critical
  refute_finding "$output" otel.exporter_queue_saturated
  echo "$output" | jq -e '[.findings[] | select(.id == "otel.exporter_enqueue_failed") | .evidence[]] | any(. == "Queue: 20 of 20 batches (100%)")'
  echo "$output" | jq -e '[.findings[] | select(.id == "otel.exporter_send_failed") | .evidence[0]] == ["send_failed: +80 spans in the 30s between the two scrapes (2.6/s)"]'
  echo "$output" | jq -e '.notes[0] | contains("_total suffix")'
  assert_golden "$output" "$SKILL" health-export-failing.json
}

@test "health: export failure Markdown report" {
  health export-failing
  [ "$status" -eq 1 ]
  [[ "$output" == *"## OpenTelemetry Collector health"* ]]
  assert_golden "$output" "$SKILL" health-export-failing.md
}

@test "health: memory_limiter refusals with legacy metric names" {
  health memory-limiter --json
  [ "$status" -eq 1 ]
  assert_finding "$output" otel.memory_limiter_refusing high
  assert_finding "$output" otel.receiver_refused high
  assert_finding "$output" otel.exporter_queue_saturated high
  echo "$output" | jq -e '[.findings[] | select(.id == "otel.memory_limiter_refusing") | .evidence[]] | any(. == "Process RSS: 480Mi")'
  assert_golden "$output" "$SKILL" health-memory-limiter.json
}

@test "health: no data received during the interval" {
  health no-traffic --json
  [ "$status" -eq 1 ]
  assert_finding "$output" otel.no_data_received medium
  echo "$output" | jq -e '[.findings[] | select(.id == "otel.no_data_received") | .route_to] == ["k8s-service-connectivity"]'
}

@test "health: restart between scrapes and a non-collector endpoint" {
  health restarted --json
  [ "$status" -eq 1 ]
  assert_finding "$output" otel.collector_restarted high
  health not-collector --json
  [ "$status" -eq 1 ]
  assert_finding "$output" otel.metrics_missing high
}

@test "health: Kubernetes pods with an OOM kill, a crash loop and log evidence" {
  health k8s --json
  [ "$status" -eq 1 ]
  assert_finding "$output" otel.pod_oom_killed high
  assert_finding "$output" otel.pod_restarting high
  assert_finding "$output" otel.log_startup_error critical
  assert_finding "$output" otel.log_export_failed high
  assert_finding "$output" otel.log_memory_limiter high
  assert_finding "$output" otel.gomemlimit_unset low
  assert_finding "$output" otel.metrics_not_collected info
  echo "$output" | jq -e '[.findings[] | select(.id == "otel.pod_oom_killed") | .route_to] == ["k8s-oom-forensics"]'
  echo "$output" | jq -e '[.findings[] | select(.id == "otel.log_startup_error") | .excerpt] | .[0] | contains("unknown type: \"logging\"")'
  echo "$output" | jq -e '[.findings[] | select(.id == "otel.log_export_failed") | .evidence[]] | any(. == "Components: otlp_grpc/tempo")'
  echo "$output" | jq -e '[.findings[] | select(.id == "otel.metrics_not_collected") | .next_steps[0]] | .[0] | startswith("Proposed (HUMAN-RUN): kubectl port-forward")'
  assert_golden "$output" "$SKILL" health-k8s.json
}

@test "health: Kubernetes Markdown report" {
  health k8s
  [ "$status" -eq 1 ]
  assert_golden "$output" "$SKILL" health-k8s.md
}

@test "health: usage errors exit 2" {
  run_skill "$SKILL" otelcol-health.sh
  [ "$status" -eq 2 ]
  run_skill "$SKILL" otelcol-health.sh --metrics-url localhost:8888/metrics
  [ "$status" -eq 2 ]
  run_skill "$SKILL" otelcol-health.sh --metrics-url http://localhost:8888/metrics --interval 2x
  [ "$status" -eq 2 ]
  run_skill "$SKILL" otelcol-health.sh --metrics-url http://localhost:8888/metrics --interval 0s
  [ "$status" -eq 2 ]
  run_skill "$SKILL" otelcol-health.sh --k8s -n observability
  [ "$status" -eq 2 ]
  run_skill "$SKILL" otelcol-health.sh --from-dir "$BATS_TEST_TMPDIR"
  [ "$status" -eq 2 ]
  run_skill "$SKILL" otelcol-health.sh --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage: otelcol-health.sh"* ]]
}
