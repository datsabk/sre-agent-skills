#!/usr/bin/env bats
# Replays a capture recorded from the kind scenario (record-fixtures workflow).
bats_require_minimum_version 1.5.0

setup() {
  load ../helpers
  SKILL=k8s-pdb-drain-readiness
  DIR="$(fixture "$SKILL" recorded-worker)"
  [ -d "$DIR" ] || skip "no recorded fixture yet (run the record-fixtures workflow)"
}

@test "recorded kind worker: blocked by solo, unmanaged orphan, emptyDir scratch" {
  run_skill "$SKILL" drain-readiness.sh --from-dir "$DIR" --json
  [ "$status" -eq 1 ]
  for id in drain.verdict drain.pdb_blocks drain.unmanaged_pod drain.emptydir_data drain.pdb_stall; do
    assert_finding "$output" "$id"
  done
  jq -e '.synthetic == false' "$DIR/meta.json"
  assert_golden "$output" "$SKILL" recorded-worker.json
}

@test "recorded kind worker: Markdown report" {
  run_skill "$SKILL" drain-readiness.sh --from-dir "$DIR"
  [ "$status" -eq 1 ]
  assert_golden "$output" "$SKILL" recorded-worker.md
}
