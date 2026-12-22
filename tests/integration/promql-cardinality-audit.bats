#!/usr/bin/env bats
# Live tests: promql-cardinality-audit against the compose stack in
# scenarios/promql-cardinality-audit (Prometheus scraping avalanche on :9090).
bats_require_minimum_version 1.5.0

PROM=http://localhost:9090

setup_file() {
  load integration_helpers
  bash "$BATS_TEST_DIRNAME/../../scenarios/promql-cardinality-audit/wait.sh"
  # Churn needs at least one rotation of avalanche's series (every 60s).
  local waited=0
  until curl -fsS -G "$PROM/api/v1/query" --data-urlencode 'query=count(count by (cycle_id) ({job="avalanche"})) >= 2' |
    jq -e '.data.result | length > 0' >/dev/null 2>&1; do
    [ "$waited" -lt 180 ] || break
    sleep 5
    waited=$((waited + 5))
  done
}

setup() {
  load ../helpers
  SKILL=promql-cardinality-audit
}

@test "live: avalanche histogram, numeric series_id label and dominant job are found" {
  run_skill "$SKILL" cardinality-audit.sh --url "$PROM" --json
  [ "$status" -eq 1 ]
  assert_finding "$output" cardinality.histogram_bucket_explosion
  assert_finding "$output" cardinality.job_dominates
  assert_finding "$output" cardinality.unbounded_label_values
  echo "$output" | jq -e '[.findings[] | select(.id == "cardinality.histogram_bucket_explosion") | .object | startswith("metric/avalanche_histogram_metric_")] | any'
  echo "$output" | jq -e '[.findings[] | select(.id == "cardinality.job_dominates") | .object] | index("job/avalanche") != null'
  echo "$output" | jq -e '[.findings[] | select(.id == "cardinality.unbounded_label_values") | .object] | index("label/series_id") != null'
  echo "$output" | jq -e '.notes[0] | startswith("Server: Prometheus 3.")'
}

@test "live: rotating series are reported as churn" {
  run_skill "$SKILL" cardinality-audit.sh --url "$PROM" --json
  [ "$status" -eq 1 ]
  assert_finding "$output" cardinality.high_churn
}

@test "live: --metric breaks down one avalanche metric" {
  metric=$(curl -fsS -G "$PROM/api/v1/label/__name__/values" --data-urlencode 'match[]={job="avalanche"}' |
    jq -r '[.data[] | select(startswith("avalanche_gauge_metric_"))] | first')
  run_skill "$SKILL" cardinality-audit.sh --url "$PROM" --metric "$metric" --json
  [ "$status" -eq 1 ]
  assert_finding "$output" cardinality.metric_label_breakdown info
  echo "$output" | jq -e '[.findings[] | select(.id == "cardinality.metric_label_breakdown") | .evidence[] | select(contains("series_id 1000"))] | length == 1'
}

@test "live: --save-dir writes a capture that replays to the same findings" {
  dir="$BATS_TEST_TMPDIR/capture"
  run_skill "$SKILL" cardinality-audit.sh --url "$PROM" --save-dir "$dir" --json
  [ "$status" -eq 1 ]
  live_ids=$(echo "$output" | jq -c '[.findings[].id] | unique')
  jq -e '.synthetic == false' "$dir/meta.json"
  [ -f "$dir/tsdb.json" ] && [ -f "$dir/label_values.json" ]
  run_skill "$SKILL" cardinality-audit.sh --from-dir "$dir" --json
  [ "$status" -eq 1 ]
  [ "$(echo "$output" | jq -c '[.findings[].id] | unique')" = "$live_ids" ]
}
