#!/usr/bin/env bats
# Replays a capture recorded from the compose scenario (record-fixtures workflow).
bats_require_minimum_version 1.5.0

setup() {
  load ../helpers
  SKILL=promql-cardinality-audit
  DIR="$(fixture "$SKILL" recorded-avalanche)"
  [ -d "$DIR" ] || skip "no recorded fixture yet (run the record-fixtures workflow)"
}

@test "recorded avalanche stack: histogram, numeric ID label and dominant job" {
  run_skill "$SKILL" cardinality-audit.sh --from-dir "$DIR" --json
  [ "$status" -eq 1 ]
  for id in cardinality.histogram_bucket_explosion cardinality.job_dominates cardinality.unbounded_label_values; do
    assert_finding "$output" "$id"
  done
  jq -e '.synthetic == false' "$DIR/meta.json"
}
