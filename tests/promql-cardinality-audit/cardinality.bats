#!/usr/bin/env bats
# Fixture-based tests for skills/promql-cardinality-audit/scripts/cardinality-audit.sh
bats_require_minimum_version 1.5.0

setup() {
  load ../helpers
  SKILL=promql-cardinality-audit
}

audit() { run_skill "$SKILL" cardinality-audit.sh --from-dir "$(fixture "$SKILL" "$1")" "${@:2}"; }

@test "healthy server: no findings, exit 0, summary notes" {
  audit healthy --json
  [ "$status" -eq 0 ]
  [ "$(echo "$output" | jq '.findings | length')" -eq 0 ]
  echo "$output" | jq -e '.notes[0] == "Server: Prometheus 3.17.0; up 12d3h; retention 15d."'
  echo "$output" | jq -e '[.notes[] | select(startswith("Head block: 4210 series"))] | length == 1'
  assert_golden "$output" "$SKILL" healthy.json
}

@test "label explosion: histogram buckets, UUID and URL-path labels, dominant job" {
  audit label-explosion --json
  [ "$status" -eq 1 ]
  assert_finding "$output" cardinality.histogram_bucket_explosion high
  assert_finding "$output" cardinality.unbounded_label_values high
  assert_finding "$output" cardinality.job_dominates high
  assert_finding "$output" cardinality.high_series_metric medium
  refute_finding "$output" cardinality.high_churn
  echo "$output" | jq -e '[.findings[] | select(.id == "cardinality.histogram_bucket_explosion") | .evidence[] | select(contains("About 20 buckets"))] | length == 1'
  echo "$output" | jq -e '[.findings[] | select(.object == "label/user_id") | .title] == ["Label `user_id` holds UUIDs (48000 values): an unbounded identifier"]'
  echo "$output" | jq -e '[.findings[] | select(.object == "label/path") | .evidence[] | select(contains("URL paths with IDs"))] | length == 1'
  # _count and _sum of a flagged histogram are part of it, not separate findings
  echo "$output" | jq -e '[.findings[] | select(.object == "metric/http_request_duration_seconds_count")] | length == 0'
  assert_golden "$output" "$SKILL" label-explosion.json
}

@test "label explosion: proposals are HUMAN-RUN with blast radius from loaded rules" {
  audit label-explosion --json
  echo "$output" | jq -e '[.findings[] | .next_steps[] | select(startswith("Proposed (HUMAN-RUN)"))] | all(contains("Blast radius:") and contains("Rollback:"))'
  echo "$output" | jq -e '[.findings[] | select(.object == "label/user_id") | .next_steps[] | select(contains("record `user:http_requests:rate5m`"))] | length == 1'
  echo "$output" | jq -e '[.findings[] | select(.id == "cardinality.histogram_bucket_explosion") | .next_steps[] | select(contains("alert `PaymentsHighLatency`"))] | length >= 1'
  echo "$output" | jq -e '[.findings[] | select(.id == "cardinality.job_dominates") | .next_steps[] | select(contains("sample_limit: 541000"))] | length == 1'
}

@test "label explosion Markdown report" {
  audit label-explosion
  [ "$status" -eq 1 ]
  [[ "$output" == *"## PromQL cardinality audit"* ]]
  assert_golden "$output" "$SKILL" label-explosion.md
}

@test "--metric breaks one metric down by label and flags a label only it carries" {
  audit label-explosion --metric http_requests_total --json
  [ "$status" -eq 1 ]
  assert_finding "$output" cardinality.metric_label_breakdown info
  echo "$output" | jq -e '[.findings[] | select(.id == "cardinality.metric_label_breakdown") | .evidence[] | select(contains("order_id 1000+ (numeric IDs)"))] | length == 1'
  echo "$output" | jq -e '[.findings[] | select(.object == "metric/http_requests_total label/order_id") | .severity] == ["high"]'
  # user_id and path are already flagged server-wide, so they are not repeated per metric
  echo "$output" | jq -e '[.findings[] | select(.object == "metric/http_requests_total label/user_id")] | length == 0'
  assert_golden "$output" "$SKILL" label-explosion-metric.json
}

@test "--metric with no series is reported" {
  audit healthy --metric does_not_exist --json
  [ "$status" -eq 1 ]
  assert_finding "$output" cardinality.metric_not_found low
}

@test "churn: series turnover, the churning job and the label that rotates" {
  audit churn --json
  [ "$status" -eq 1 ]
  assert_finding "$output" cardinality.high_churn high
  echo "$output" | jq -e '[.findings[] | select(.id == "cardinality.high_churn") | .evidence[] | select(contains("batch-runner 380000"))] | length == 1'
  echo "$output" | jq -e '[.findings[] | select(.id == "cardinality.high_churn") | .evidence[] | select(contains("values of `run_id`"))] | length == 1'
  echo "$output" | jq -e '[.findings[] | select(.object == "label/container_id") | .evidence[] | select(contains("long hex IDs"))] | length == 1'
  assert_finding "$output" cardinality.unbounded_label_values medium
  assert_golden "$output" "$SKILL" churn.json
}

@test "Thanos Query without /status/tsdb: points to supported components, still checks jobs" {
  audit thanos-query --json
  [ "$status" -eq 1 ]
  assert_finding "$output" cardinality.tsdb_status_unavailable medium
  echo "$output" | jq -e '[.findings[] | select(.id == "cardinality.tsdb_status_unavailable") | .evidence[] | select(contains("v0.40.0"))] | length == 1'
  assert_finding "$output" cardinality.job_dominates high
  echo "$output" | jq -e '.gaps | length == 1 and (.[0] | contains("404"))'
  assert_golden "$output" "$SKILL" thanos-query.json
}

@test "Mimir: points to the cardinality API, churn unknown" {
  audit mimir --json
  [ "$status" -eq 1 ]
  assert_finding "$output" cardinality.tsdb_status_unavailable medium
  echo "$output" | jq -e '[.findings[0].next_steps[] | select(contains("/api/v1/cardinality/label_names"))] | length == 1'
  echo "$output" | jq -e '[.notes[] | select(startswith("Churn unknown"))] | length == 1'
  assert_golden "$output" "$SKILL" mimir.json
}

@test "VictoriaMetrics TSDB stats are normalized; labels are not sampled without limit support" {
  audit victoriametrics --json
  [ "$status" -eq 1 ]
  assert_finding "$output" cardinality.high_series_metric high
  assert_finding "$output" cardinality.high_value_count_label medium
  echo "$output" | jq -e '[.findings[] | select(.id == "cardinality.high_value_count_label") | .evidence[] | select(contains("not sampled"))] | length == 1'
  echo "$output" | jq -e '.notes[0] | startswith("Server: VictoriaMetrics")'
  assert_golden "$output" "$SKILL" victoriametrics.json
}

@test "usage errors exit 2" {
  run_skill "$SKILL" cardinality-audit.sh
  [ "$status" -eq 2 ]
  run_skill "$SKILL" cardinality-audit.sh --url localhost:9090
  [ "$status" -eq 2 ]
  run_skill "$SKILL" cardinality-audit.sh --url https://admin:secret@prometheus.example.com
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"--bearer-token-file"* ]]
  run_skill "$SKILL" cardinality-audit.sh --url http://localhost:9090 --top 0
  [ "$status" -eq 2 ]
  run_skill "$SKILL" cardinality-audit.sh --url http://localhost:9090 --top 20000
  [ "$status" -eq 2 ]
  run_skill "$SKILL" cardinality-audit.sh --url http://localhost:9090 -n shop
  [ "$status" -eq 2 ]
  run_skill "$SKILL" cardinality-audit.sh --url http://localhost:9090 --bogus
  [ "$status" -eq 2 ]
  run_skill "$SKILL" cardinality-audit.sh --url http://localhost:9090 --bearer-token-file /does/not/exist
  [ "$status" -eq 2 ]
}

@test "--help" {
  run_skill "$SKILL" cardinality-audit.sh --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage: cardinality-audit.sh --url URL"* ]]
}

@test "live mode goes through http_get and sends the bearer token from a file" {
  fakebin="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$fakebin"
  cat >"$fakebin/curl" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$CURL_LOG"
for a in "$@"; do case "$a" in -H) hdr=1 ;; @*) [ "${hdr:-}" = 1 ] && cat "${a#@}" >>"$CURL_LOG" ;; esac; done
url="${*: -1}"
case "$url" in
  */api/v1/query\?*) echo '{"status":"success","data":{"resultType":"vector","result":[]}}' ;;
  */status/buildinfo) echo '{"status":"success","data":{"version":"3.17.0"}}' ;;
  */status/tsdb*) echo '{"status":"success","data":{"headStats":{"numSeries":10,"numLabelPairs":20},"seriesCountByMetricName":[],"labelValueCountByLabelName":[],"memoryInBytesByLabelName":[],"seriesCountByLabelValuePair":[]}}' ;;
  *) exit 22 ;;
esac
FAKE
  chmod +x "$fakebin/curl"
  printf 'tok-123\n' >"$BATS_TEST_TMPDIR/token"
  export CURL_LOG="$BATS_TEST_TMPDIR/curl.log"
  PATH="$fakebin:$PATH" run_skill "$SKILL" cardinality-audit.sh --url http://prometheus.example.com:9090/ --bearer-token-file "$BATS_TEST_TMPDIR/token" --json
  [ "$status" -eq 0 ]
  grep -q -- '-X GET' "$CURL_LOG"
  grep -q 'Authorization: Bearer tok-123' "$CURL_LOG"
  grep -q 'query=rate%28prometheus_tsdb_head_series_created_total%5B1h%5D%29' "$CURL_LOG"
  grep -q '/api/v1/status/tsdb?limit=20&topN=20' "$CURL_LOG"
  ! grep -q 'tok-123' <<<"$output"
  echo "$output" | jq -e '.scope == "Prometheus http://prometheus.example.com:9090"'
}
