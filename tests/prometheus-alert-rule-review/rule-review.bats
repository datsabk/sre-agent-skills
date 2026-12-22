#!/usr/bin/env bats
# Fixture-based tests for skills/prometheus-alert-rule-review/scripts/rule-review.sh
bats_require_minimum_version 1.5.0

setup() {
  load ../helpers
  SKILL=prometheus-alert-rule-review
  INPUTS="$REPO_ROOT/tests/$SKILL/inputs"
}

review() { run_skill "$SKILL" rule-review.sh --from-dir "$(fixture "$SKILL" "$1")" "${@:2}"; }

ids_of() { echo "$1" | jq -c '[.findings[] | select(.id | startswith("rules.promtool") | not) | .id] | sort'; }

have_tools() {
  grep -q mikefarah <<<"$(yq --version 2>&1)" || skip "mikefarah yq v4 is not installed"
}

@test "healthy rules: no findings, exit 0, promtool OK" {
  review healthy --json
  [ "$status" -eq 0 ]
  [ "$(echo "$output" | jq '.findings | length')" -eq 0 ]
  echo "$output" | jq -e '.notes[0] | startswith("Reviewed 6 rule(s) (4 alerting, 2 recording)")'
  echo "$output" | jq -e '.notes[1] == "promtool 3.16.0 check rules: healthy.yaml OK."'
  assert_golden "$output" "$SKILL" healthy.json
}

@test "fragile rules: every expression and hygiene check fires" {
  review fragile --json
  [ "$status" -eq 1 ]
  assert_finding "$output" rules.histogram_quantile_without_le high
  assert_finding "$output" rules.counter_without_rate medium
  assert_finding "$output" rules.short_range_window high
  assert_finding "$output" rules.label_removed_by_aggregation medium
  assert_finding "$output" rules.rate_on_gauge medium
  assert_finding "$output" rules.catch_all_regex low
  assert_finding "$output" rules.irate_in_alert low
  assert_finding "$output" rules.missing_for medium
  assert_finding "$output" rules.up_without_for high
  assert_finding "$output" rules.missing_severity medium
  assert_finding "$output" rules.missing_annotations low
  assert_finding "$output" rules.recording_rule_naming low
  assert_finding "$output" rules.duplicate_alert_name medium
  assert_finding "$output" rules.no_deadman_switch low
  assert_finding "$output" rules.no_absent_alerts low
  assert_finding "$output" rules.promtool_lint low
  # up == 0 without for is reported once, as the specific finding
  echo "$output" | jq -e '[.findings[] | select(.object | endswith("alert/PaymentsTargetDown")) | .id] == ["rules.up_without_for"]'
  echo "$output" | jq -e '[.findings[] | select(.id == "rules.label_removed_by_aggregation") | .evidence[] | select(contains("Labels left after the aggregation: job."))] | length == 1'
  echo "$output" | jq -e '[.findings[] | select(.id == "rules.short_range_window") | .next_steps[] | select(contains("[2m]"))] | length == 1'
  echo "$output" | jq -e '[.findings[] | select(.id == "rules.recording_rule_naming") | .evidence[]] == ["`payments_error_ratio`: suggested `<level>:http_requests:rate5m`"]'
  assert_golden "$output" "$SKILL" fragile.json
}

@test "fragile rules Markdown report" {
  review fragile
  [ "$status" -eq 1 ]
  [[ "$output" == *"## Prometheus alert rule review"* ]]
  assert_golden "$output" "$SKILL" fragile.md
}

@test "--scrape-interval changes the window check" {
  review fragile --scrape-interval 5s --json
  [ "$status" -eq 1 ]
  refute_finding "$output" rules.short_range_window
  review fragile --scrape-interval 1m --json
  echo "$output" | jq -e '[.findings[] | select(.id == "rules.short_range_window") | .object | split(" ") | last] | sort == ["alert/PaymentsInstanceErrors"]'
  echo "$output" | jq -e '[.findings[] | select(.id == "rules.short_range_window")] | all(.severity == "high")'
}

@test "PrometheusRule resources: spec.groups, lost labels, promtool failure and repeated group" {
  review prometheusrule --json
  [ "$status" -eq 1 ]
  assert_finding "$output" rules.label_removed_by_aggregation medium
  echo "$output" | jq -e '[.findings[] | select(.id == "rules.label_removed_by_aggregation") | .object] == ["prometheusrule.yaml PrometheusRule/shop/shop-pods group/shop.pods alert/ShopPodRestarting"]'
  assert_finding "$output" rules.rate_on_gauge low
  assert_finding "$output" rules.invalid_expression high
  assert_finding "$output" rules.duplicate_group_name high
  assert_finding "$output" rules.promtool_failed high
  echo "$output" | jq -e '[.findings[] | select(.id == "rules.promtool_failed") | .evidence[] | select(contains("unclosed left parenthesis"))] | length == 1'
  assert_golden "$output" "$SKILL" prometheusrule.json
}

@test "without promtool the same findings are reported and the gap is noted" {
  review no-promtool --json
  [ "$status" -eq 1 ]
  refute_finding "$output" rules.promtool_lint
  echo "$output" | jq -e '.notes[1] == "promtool is not installed, so syntax was not validated by promtool."'
  fragile_ids=$(review fragile --json && ids_of "$output")
  review no-promtool --json
  [ "$(ids_of "$output")" = "$fragile_ids" ]
}

@test "live mode reads YAML inputs and matches the recorded fixture" {
  have_tools
  run_skill "$SKILL" rule-review.sh "$INPUTS/fragile.yaml" --json
  [ "$status" -eq 1 ]
  live=$(ids_of "$output")
  review fragile --json
  [ "$(ids_of "$output")" = "$live" ]
}

@test "live mode runs promtool when it is installed" {
  have_tools
  command -v promtool >/dev/null 2>&1 || skip "promtool is not installed"
  run_skill "$SKILL" rule-review.sh "$INPUTS/prometheusrule.yaml" --json
  [ "$status" -eq 1 ]
  assert_finding "$output" rules.promtool_failed high
  echo "$output" | jq -e '[.notes[] | select(test("^promtool .* check rules: .*shop-pods OK"))] | length == 1'
  ! grep -q "$BATS_TEST_TMPDIR" <<<"$output"
}

@test "usage and input errors exit 2" {
  run_skill "$SKILL" rule-review.sh
  [ "$status" -eq 2 ]
  run_skill "$SKILL" rule-review.sh "$INPUTS/healthy.yaml" --scrape-interval fast
  [ "$status" -eq 2 ]
  run_skill "$SKILL" rule-review.sh "$INPUTS/healthy.yaml" --scrape-interval 0s
  [ "$status" -eq 2 ]
  run_skill "$SKILL" rule-review.sh "$INPUTS/healthy.yaml" --bogus
  [ "$status" -eq 2 ]
  run_skill "$SKILL" rule-review.sh /does/not/exist.yaml
  [ "$status" -eq 2 ]
  printf '{"apiVersion": "v1", "kind": "ConfigMap", "data": {}}\n' >"$BATS_TEST_TMPDIR/cm.json"
  run_skill "$SKILL" rule-review.sh "$BATS_TEST_TMPDIR/cm.json"
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"no rules found"* ]]
}

@test "--help" {
  run_skill "$SKILL" rule-review.sh --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage: rule-review.sh FILE..."* ]]
}
