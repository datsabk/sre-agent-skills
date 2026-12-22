#!/usr/bin/env bats
# Replays a capture recorded from the kind scenario (record-fixtures workflow).
bats_require_minimum_version 1.5.0

setup() {
  load ../helpers
  SKILL=k8s-rbac-audit
  DIR="$(fixture "$SKILL" recorded-namespace)"
  [ -d "$DIR" ] || skip "no recorded fixture yet (run the record-fixtures workflow)"
}

@test "recorded kind namespace: every sre-rbac finding" {
  run_skill "$SKILL" rbac-audit.sh --from-dir "$DIR" -n sre-rbac --json
  [ "$status" -eq 1 ]
  for id in rbac.cluster_admin rbac.wildcard rbac.escalation_verbs rbac.secrets_read rbac.dangling_subject rbac.pod_privileged_token; do
    assert_finding "$output" "$id"
  done
  jq -e '.synthetic == false' "$DIR/meta.json"
}

@test "recorded kind namespace: who-can get secrets lists reader and deployer" {
  run_skill "$SKILL" rbac-audit.sh --from-dir "$DIR" --who-can get secrets -n sre-rbac --json
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '[.findings[].object] | index("serviceaccount/sre-rbac/reader") != null and index("serviceaccount/sre-rbac/deployer") != null'
}
