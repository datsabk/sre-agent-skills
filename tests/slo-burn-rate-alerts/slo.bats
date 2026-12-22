#!/usr/bin/env bats
# Fixture-based tests for skills/slo-burn-rate-alerts/scripts/slo-burn-rate.sh
bats_require_minimum_version 1.5.0

setup() {
  load ../helpers
  SKILL=slo-burn-rate-alerts
  ERR='sum(rate(http_requests_total{job="checkout",code=~"5.."}[{{range}}]))'
  TOT='sum(rate(http_requests_total{job="checkout"}[{{range}}]))'
}

slo() { run_skill "$SKILL" slo-burn-rate.sh "$@"; }
replay() { slo --from-dir "$(fixture "$SKILL" "$1")" "${@:2}"; }
flags() { slo --service checkout --objective 99.9 --window 30d --errors "$ERR" --total "$TOT" "$@"; }

@test "99.9% over 30d: rules YAML from flags matches the golden file" {
  flags
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  [[ "$output" == *"record: slo:sli_error:ratio_rate3d"* ]]
  [[ "$output" == *'slo:sli_error:ratio_rate1h{service="checkout"} > 0.0144'* ]]
  [[ "$output" == *'slo:sli_error:ratio_rate30m{service="checkout"} > 0.006'* ]]
  [[ "$output" == *'slo:sli_error:ratio_rate1d{service="checkout"} > 0.003'* ]]
  [[ "$output" == *'slo:sli_error:ratio_rate6h{service="checkout"} > 0.001'* ]]
  assert_golden "$output" "$SKILL" checkout-availability.yaml
}

@test "replaying the saved SLO capture gives the same YAML as the flags" {
  replay checkout-availability
  [ "$status" -eq 0 ]
  assert_golden "$output" "$SKILL" checkout-availability.yaml
}

@test "99.5% over 28d with labels and a multi-line latency SLI matches the golden file" {
  replay checkout-latency-28d
  [ "$status" -eq 0 ]
  [[ "$output" == *'{service="checkout",slo="latency",team="payments"} > 0.072'* ]]
  [[ "$output" == *"(2.14% of the budget)"* ]]
  [ "$(printf '%s\n' "$output" | grep -c '^      - record: ')" -eq 7 ]
  [ "$(printf '%s\n' "$output" | grep -c '^      - alert: ')" -eq 2 ]
  assert_golden "$output" "$SKILL" checkout-latency-28d.yaml
}

@test "the generated YAML parses and has the expected rule structure" {
  command -v yq >/dev/null || skip "yq is not installed"
  replay checkout-latency-28d
  run yq -o=json '.' <<<"$output"
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.groups | length == 1'
  echo "$output" | jq -e '[.groups[0].rules[] | .record // empty] == ["slo:sli_error:ratio_rate5m","slo:sli_error:ratio_rate30m","slo:sli_error:ratio_rate1h","slo:sli_error:ratio_rate2h","slo:sli_error:ratio_rate6h","slo:sli_error:ratio_rate1d","slo:sli_error:ratio_rate3d"]'
  echo "$output" | jq -e '[.groups[0].rules[] | select(.alert) | .labels.severity] == ["page","ticket"]'
  echo "$output" | jq -e '.groups[0].rules[6].expr | contains("[3d]") and (contains("{{range}}") | not)'
}

@test "promtool check rules accepts the generated rules (skipped without promtool)" {
  command -v promtool >/dev/null || skip "promtool is not installed"
  for case in checkout-availability checkout-latency-28d batch-90; do
    replay "$case"
    [ "$status" -eq 0 ]
    printf '%s\n' "$output" >"$BATS_TEST_TMPDIR/$case.yaml"
    run promtool check rules "$BATS_TEST_TMPDIR/$case.yaml"
    [ "$status" -eq 0 ]
    [[ "$output" == *"SUCCESS: 9 rules found"* ]]
  done
}

@test "promtool unit tests: outage pages, spike resets, slow burn tickets (skipped without promtool)" {
  command -v promtool >/dev/null || skip "promtool is not installed"
  replay checkout-availability
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" >"$BATS_TEST_TMPDIR/rules.yaml"
  cp "$REPO_ROOT/tests/$SKILL/promtool/checkout-availability.test.yaml" "$BATS_TEST_TMPDIR/"
  run promtool test rules "$BATS_TEST_TMPDIR/checkout-availability.test.yaml"
  echo "$output"
  [ "$status" -eq 0 ]
}

@test "invalid PromQL is rejected by promtool with exit 2 (skipped without promtool)" {
  command -v promtool >/dev/null || skip "promtool is not installed"
  slo --service checkout --objective 99.9 --errors 'sum(rate(x[{{range}}])' --total "$TOT"
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"promtool check rules rejected"* ]]
  [ -z "$output" ]
}

@test "--explain: budget, budget spent at trigger and time to exhaustion (99.9%, 30d)" {
  replay checkout-availability --json
  [ "$status" -eq 0 ]
  for id in slo.error_budget slo.page_fast_burn slo.page_slow_burn slo.ticket_fast_burn slo.ticket_slow_burn; do
    assert_finding "$output" "$id" info
  done
  refute_finding "$output" slo.alert_cannot_fire
  echo "$output" | jq -e '.findings[] | select(.id == "slo.error_budget") | .title | contains("43.2 minutes")'
  echo "$output" | jq -e '[.findings[] | select(.id == "slo.page_fast_burn") | .evidence[]] | index("Budget spent when it fires: 2% (14.4 x 1h / 30d), for any constant error rate above the threshold") != null'
  echo "$output" | jq -e '[.findings[] | select(.id == "slo.page_fast_burn") | .evidence[] | select(startswith("Time to exhaustion at 14.4x: 2d2h"))] | length == 1'
  echo "$output" | jq -e '[.findings[] | select(.id == "slo.ticket_slow_burn") | .evidence[] | select(startswith("Time to exhaustion at 1x: 30d"))] | length == 1'
  echo "$output" | jq -e '[.findings[] | select(.id == "slo.page_slow_burn") | .evidence[] | select(startswith("Detection time at 100% errors: 2m10s"))] | length == 1'
  assert_golden "$output" "$SKILL" checkout-availability.json
}

@test "--explain Markdown report (99.9%, 30d)" {
  replay checkout-availability --explain
  [ "$status" -eq 0 ]
  [[ "$output" == *"## SLO burn-rate alerts"* ]]
  assert_golden "$output" "$SKILL" checkout-availability.md
}

@test "--explain over 28d reports the higher budget share and the 30-day note" {
  replay checkout-latency-28d --json
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.findings[] | select(.id == "slo.page_fast_burn") | .title | contains("2.14%")'
  echo "$output" | jq -e '.findings[] | select(.id == "slo.error_budget") | .title | contains("201.6 minutes")'
  echo "$output" | jq -e '[.notes[] | select(contains("Over 28d they spend 2.14%, 5.36%, 10.71%, 10.71%"))] | length == 1'
  assert_golden "$output" "$SKILL" checkout-latency-28d.json
}

@test "a 90% objective: the 14.4x condition can never fire (high finding, YAML warning)" {
  replay batch-90 --json
  [ "$status" -eq 1 ]
  assert_finding "$output" slo.alert_cannot_fire high
  echo "$output" | jq -e '[.findings[] | select(.id == "slo.alert_cannot_fire") | .evidence[]] | index("14.4x over 1h/5m: threshold 1.44 > 1") != null'
  echo "$output" | jq -e '.findings[] | select(.id == "slo.page_slow_burn") | .title | contains("fires after 5%")'
  assert_golden "$output" "$SKILL" batch-90.json
  replay batch-90
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"14.4x condition over 1h and 5m can never fire"* ]]
}

@test "--save-dir keeps the SLO as slo.json and --from-dir replays it" {
  dir="$BATS_TEST_TMPDIR/saved"
  flags --labels team=payments --save-dir "$dir"
  [ "$status" -eq 0 ]
  first="$output"
  jq -e '.service == "checkout" and .objective == "99.9" and .labels.team == "payments"' "$dir/slo.json"
  jq -e '.tool == "slo-burn-rate"' "$dir/meta.json"
  slo --from-dir "$dir"
  [ "$status" -eq 0 ]
  [ "$output" = "$first" ]
}

@test "--objective accepts a trailing percent sign" {
  slo --service checkout --objective 99.9% --errors "$ERR" --total "$TOT" --json
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.scope == "SLO checkout, 99.9% over 30d"'
}

@test "invalid objectives are usage errors" {
  for bad in 0 0.0 100 100.0 150 -1 abc 99.9.9 99.1234567; do
    slo --service checkout --objective "$bad" --errors "$ERR" --total "$TOT"
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"--objective"* ]]
  done
}

@test "expressions without {{range}} are usage errors" {
  slo --service checkout --objective 99.9 --errors 'sum(rate(x[5m]))' --total "$TOT"
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"--errors must contain {{range}}"* ]]
  slo --service checkout --objective 99.9 --errors "$ERR" --total 'sum(rate(y[5m]))'
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"--total must contain {{range}}"* ]]
}

@test "other usage errors exit 2" {
  slo
  [ "$status" -eq 2 ]
  slo --objective 99.9 --errors "$ERR" --total "$TOT"
  [ "$status" -eq 2 ]
  flags --window 2d
  [ "$status" -eq 2 ]
  flags --window 30days
  [ "$status" -eq 2 ]
  flags --labels severity=critical
  [ "$status" -eq 2 ]
  flags --labels 'team=a,,slo=b'
  [ "$status" -eq 2 ]
  flags --labels 'team=a,team=b'
  [ "$status" -eq 2 ]
  flags --labels '9x=a'
  [ "$status" -eq 2 ]
  flags -n shop
  [ "$status" -eq 2 ]
  slo --from-dir "$(fixture "$SKILL" checkout-availability)" --service other
  [ "$status" -eq 2 ]
  flags --bogus
  [ "$status" -eq 2 ]
}

@test "--help exits 0" {
  slo --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage: slo-burn-rate.sh"* ]]
}
