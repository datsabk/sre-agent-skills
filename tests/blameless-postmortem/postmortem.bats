#!/usr/bin/env bats
# Fixture-based tests for skills/blameless-postmortem/scripts/{timeline,blameless-lint}.sh
bats_require_minimum_version 1.5.0

setup() {
  load ../helpers
  SKILL=blameless-postmortem
  IN="$REPO_ROOT/tests/$SKILL/inputs"
}

timeline() { run_skill "$SKILL" timeline.sh --from-dir "$(fixture "$SKILL" "$1")" "${@:2}"; }
lint() { run_skill "$SKILL" blameless-lint.sh --from-dir "$(fixture "$SKILL" "$1")" "${@:2}"; }

# ---- timeline.sh ----

@test "timeline: events, API alerts and a change log merge into one UTC-sorted table" {
  timeline incident --json
  [ "$status" -eq 1 ]
  assert_finding "$output" postmortem.timeline info
  assert_finding "$output" postmortem.change_before_alert info
  assert_finding "$output" postmortem.ambiguous_time low
  refute_finding "$output" postmortem.events_may_have_expired
  table=$(echo "$output" | jq -r '.notes[-1]')
  [[ "$table" == *"| Time (UTC) | Source | Event | Details |"* ]]
  # Sorted by UTC time; the +01:00 change lands at 10:45Z; the eventTime-only event is kept.
  times=$(printf '%s\n' "$table" | sed -n 's/^| \(2026-[^ ]*\) |.*/\1/p' | tr '\n' ' ')
  [ "$times" = "2026-01-01T10:40:00Z 2026-01-01T10:40:30Z 2026-01-01T10:40:31Z 2026-01-01T10:41:10Z 2026-01-01T10:45:00Z 2026-01-01T10:48:00Z 2026-01-01T10:50:12Z 2026-01-01T10:51:00Z 2026-01-01T10:55:00Z 2026-01-01T11:20:00Z 2026-01-01T11:21:00Z " ]
  [[ "$table" == *"| 2026-01-01T10:45:00Z | change | enable feature flag new-cart for 50% of users | actor: release-manager |"* ]]
  # Two Event objects with the same object, reason and message collapse: 30 + 5.
  [[ "$table" == *"Readiness probe failed: HTTP probe failed with statuscode: 503 (x35, last 2026-01-01T11:30:00Z)"* ]]
  [[ "$table" == *"firing: ErrorBudgetBurnPage | severity=page service=checkout: checkout is burning its error budget fast (still silenced at export)"* ]]
  echo "$output" | jq -e '.gaps == ["change log entry 4 has no parseable time (\"soon\"); skipped"]'
  echo "$output" | jq -e '[.notes[] | select(contains("--event-ttl (1h by default)"))] | length == 1'
  assert_golden "$output" "$SKILL" timeline-incident.json
}

@test "timeline: Markdown report" {
  timeline incident
  [ "$status" -eq 1 ]
  [[ "$output" == *"## Incident timeline"* ]]
  assert_golden "$output" "$SKILL" timeline-incident.md
}

@test "timeline: webhook payloads collapse repeats, add the resolved time, and flag expired events" {
  timeline expired --json
  [ "$status" -eq 1 ]
  assert_finding "$output" postmortem.events_may_have_expired medium
  echo "$output" | jq -e '.findings[] | select(.id == "postmortem.events_may_have_expired") | .title | contains("3h16m after the first alert")'
  table=$(echo "$output" | jq -r '.notes[-1]')
  [ "$(printf '%s\n' "$table" | grep -c 'firing: CheckoutHighErrorRate')" -eq 1 ]
  [[ "$table" == *"| 2026-01-01T09:47:30Z | alert | resolved: CheckoutHighErrorRate | after 1h42m |"* ]]
  assert_golden "$output" "$SKILL" timeline-expired.json
}

@test "timeline: a clean capture has only the info finding and exits 0" {
  timeline quiet --json
  [ "$status" -eq 0 ]
  [ "$(echo "$output" | jq '[.findings[] | select(.severity != "info")] | length')" -eq 0 ]
  echo "$output" | jq -e '[.notes[] | select(startswith("No Alertmanager alerts given"))] | length == 1'
  assert_golden "$output" "$SKILL" timeline-quiet.json
}

@test "timeline: --since and --until filter the table" {
  timeline incident --json --since 2026-01-01T10:50:00Z --until 2026-01-01T11:00:00+00:00
  [ "$status" -eq 1 ]
  table=$(echo "$output" | jq -r '.notes[-1]')
  [ "$(printf '%s\n' "$table" | grep -c '^| 2026-')" -eq 4 ]
  [[ "$table" != *"deploy checkout 2.4.0"* ]]
  [[ "$table" == *"Readiness probe failed"* ]]
  echo "$output" | jq -e '.scope | endswith("2026-01-01T10:50:00Z to 2026-01-01T11:00:00+00:00")'
}

@test "timeline: raw input files (JSON lines change log) give the same findings as the fixture" {
  timeline incident --json
  want=$(echo "$output" | jq -c '{findings, notes, gaps}')
  run_skill "$SKILL" timeline.sh --events "$IN/events.json" --alerts "$IN/alerts-api.json" --changes "$IN/changes.jsonl" --json
  [ "$status" -eq 1 ]
  [ "$(echo "$output" | jq -c '{findings, notes, gaps}')" = "$want" ]
  echo "$output" | jq -e '.context == "n/a"'
}

@test "timeline: --save-dir normalizes change times to UTC and replays" {
  dir="$BATS_TEST_TMPDIR/saved"
  run_skill "$SKILL" timeline.sh --changes "$IN/changes.jsonl" --save-dir "$dir" --json
  [ "$status" -eq 1 ]
  jq -e '[.[0].docs[][] | .time_zone] == ["Z", "+01:00", "none", "none"]' "$dir/changes.json"
  run_skill "$SKILL" timeline.sh --from-dir "$dir" --json
  [ "$status" -eq 1 ]
  assert_finding "$output" postmortem.ambiguous_time low
}

@test "timeline: usage and input errors exit 2" {
  run_skill "$SKILL" timeline.sh
  [ "$status" -eq 2 ]
  run_skill "$SKILL" timeline.sh --events "$IN/events.json" -n shop
  [ "$status" -eq 2 ]
  run_skill "$SKILL" timeline.sh --events "$IN/events.json" --since yesterday
  [ "$status" -eq 2 ]
  run_skill "$SKILL" timeline.sh --from-dir "$(fixture "$SKILL" incident)" --alerts "$IN/alerts-api.json"
  [ "$status" -eq 2 ]
  printf '{not json' >"$BATS_TEST_TMPDIR/bad.json"
  run_skill "$SKILL" timeline.sh --alerts "$BATS_TEST_TMPDIR/bad.json"
  [ "$status" -eq 2 ]
  run_skill "$SKILL" timeline.sh --events /does/not/exist.json
  [ "$status" -eq 2 ]
  run_skill "$SKILL" timeline.sh --bogus
  [ "$status" -eq 2 ]
  run_skill "$SKILL" timeline.sh --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage: timeline.sh"* ]]
}

# ---- blameless-lint.sh ----

@test "lint: fixtures match their Markdown sources" {
  for case in good bad no-timezone; do
    [ "$(jq -Rs . "$IN/$case-postmortem.md")" = "$(jq -c . "$(fixture "$SKILL" "$case")/postmortem.json")" ]
  done
}

@test "lint: a good postmortem passes with exit 0" {
  lint good --json
  [ "$status" -eq 0 ]
  [ "$(echo "$output" | jq '.findings | length')" -eq 0 ]
  echo "$output" | jq -e '.notes[0] | contains("10 of 10 template sections found; 4 action items")'
  assert_golden "$output" "$SKILL" lint-good.json
}

@test "lint: a bad postmortem triggers every rule" {
  lint bad --json
  [ "$status" -eq 1 ]
  assert_finding "$output" postmortem.person_as_cause high
  for id in postmortem.blame_language postmortem.missing_sections postmortem.unquantified_impact postmortem.action_item_incomplete postmortem.mixed_timezones; do
    assert_finding "$output" "$id" medium
  done
  for id in postmortem.hindsight_language postmortem.empty_sections postmortem.vague_action_item postmortem.single_root_cause; do
    assert_finding "$output" "$id" low
  done
  echo "$output" | jq -e '[.findings[] | select(.id == "postmortem.blame_language") | .title] == ["Blame language: \"careless\" (1x)", "Blame language: \"failed to\" (1x)", "Blame language: \"forgot to\" (1x)", "Blame language: \"human error\" (1x)"]'
  echo "$output" | jq -e '[.findings[] | select(.id == "postmortem.hindsight_language") | .title | capture("\"(?<w>[^\"]+)\"").w] | sort == ["just", "obviously", "should have", "simply"]'
  echo "$output" | jq -e '.findings[] | select(.id == "postmortem.person_as_cause") | .evidence | length == 2'
  echo "$output" | jq -e '.findings[] | select(.id == "postmortem.missing_sections") | .title == "Missing template sections: Contributing factors, Where we got lucky"'
  echo "$output" | jq -e '.findings[] | select(.id == "postmortem.mixed_timezones") | .title | contains("PST, UTC")'
  echo "$output" | jq -e '.findings[] | select(.id == "postmortem.action_item_incomplete") | .evidence == ["Item 1 \"Be more careful when deploying (owner: @bob)\": no priority, due date", "Item 2 \"Add an error-rate gate to the canary stage, P1\": no owner, due date"]'
  assert_golden "$output" "$SKILL" lint-bad.json
}

@test "lint: bad postmortem Markdown report" {
  lint bad
  [ "$status" -eq 1 ]
  assert_golden "$output" "$SKILL" lint-bad.md
}

@test "lint: timeline times without any timezone are flagged" {
  lint no-timezone --json
  [ "$status" -eq 1 ]
  assert_finding "$output" postmortem.timeline_no_timezone low
  refute_finding "$output" postmortem.mixed_timezones
  assert_golden "$output" "$SKILL" lint-no-timezone.json
}

@test "lint: system failures, time ranges and code are not blame" {
  printf '## Contributing factors\n\nThe readiness probe failed to connect between 10:40-10:45 UTC.\nThe cache was just in time.\n\n```\nengineer failed to deploy\n```\n<!-- they should have known better -->\n' >"$BATS_TEST_TMPDIR/pm.md"
  run_skill "$SKILL" blameless-lint.sh "$BATS_TEST_TMPDIR/pm.md" --json
  [ "$status" -eq 1 ]
  assert_finding "$output" postmortem.missing_sections medium
  refute_finding "$output" postmortem.blame_language
  refute_finding "$output" postmortem.hindsight_language
  refute_finding "$output" postmortem.mixed_timezones
}

@test "lint: the template has every section and credentials are redacted" {
  run_skill "$SKILL" blameless-lint.sh "$REPO_ROOT/skills/$SKILL/assets/postmortem-template.md" --json
  [ "$status" -eq 1 ]
  echo "$output" | jq -e '.notes[0] | contains("10 of 10 template sections found")'
  refute_finding "$output" postmortem.missing_sections
  printf '## Summary\n\nThe token=abc123secret leaked.\n' >"$BATS_TEST_TMPDIR/pm.md"
  run_skill "$SKILL" blameless-lint.sh "$BATS_TEST_TMPDIR/pm.md" --save-dir "$BATS_TEST_TMPDIR/cap" --json
  run grep -c abc123secret "$BATS_TEST_TMPDIR/cap/postmortem.json"
  [ "$output" = "0" ]
}

@test "lint: usage errors exit 2" {
  run_skill "$SKILL" blameless-lint.sh
  [ "$status" -eq 2 ]
  run_skill "$SKILL" blameless-lint.sh /does/not/exist.md
  [ "$status" -eq 2 ]
  run_skill "$SKILL" blameless-lint.sh "$IN/good-postmortem.md" "$IN/bad-postmortem.md"
  [ "$status" -eq 2 ]
  run_skill "$SKILL" blameless-lint.sh "$IN/good-postmortem.md" --bogus
  [ "$status" -eq 2 ]
  run_skill "$SKILL" blameless-lint.sh --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage: blameless-lint.sh"* ]]
}
