#!/usr/bin/env bats
# Live tests: k8s-service-connectivity against the kind scenario in sre-svc.
# kindnet (kind v0.24+) enforces NetworkPolicy, but these tests only read the API.
bats_require_minimum_version 1.5.0

setup_file() {
  load integration_helpers
  bash "$BATS_TEST_DIRNAME/../../scenarios/k8s-service-connectivity/wait.sh"
}

setup() {
  load ../helpers
  SKILL=k8s-service-connectivity
}

svc_live() { run_skill "$SKILL" service-connectivity.sh -n sre-svc "$@" --json; }

@test "live: selector typo has zero endpoints and suggests app=web" {
  svc_live web-typo
  [ "$status" -eq 1 ]
  assert_finding "$output" svc.selector_no_match critical
  echo "$output" | jq -e '[.findings[] | select(.id == "svc.selector_no_match") | .evidence[] | select(test("have app=web"))] | length == 1'
}

@test "live: named targetPort that no container declares" {
  svc_live web-port
  [ "$status" -eq 1 ]
  assert_finding "$output" svc.target_port_unresolved critical
  echo "$output" | jq -e '[.findings[] | select(.id == "svc.target_port_unresolved") | .evidence[] | select(contains("http 8080/TCP"))] | length >= 1'
}

@test "live: no Ready backend, and the default deny leaves no allowed ingress" {
  svc_live notready
  [ "$status" -eq 1 ]
  assert_finding "$output" svc.no_ready_backends critical
  assert_finding "$output" svc.netpol_blocks_all_ingress high
}

@test "live: the client namespace is denied by NetworkPolicy" {
  svc_live web --from-namespace sre-svc-client --from-labels app=client
  [ "$status" -eq 1 ]
  assert_finding "$output" svc.netpol_denied high
  refute_finding "$output" svc.no_ready_backends
  echo "$output" | jq -e '[.findings[] | select(.id == "svc.netpol_denied") | .evidence[] | select(contains("allow-frontend-http rule 1"))] | length == 1'
}

@test "live: without a client, the report names the isolating policies" {
  svc_live web
  assert_finding "$output" svc.netpol_isolated info
  refute_finding "$output" svc.selector_no_match
  refute_finding "$output" svc.no_ready_backends
  echo "$output" | jq -e '[.findings[] | select(.id == "svc.netpol_isolated") | .evidence[] | select(contains("default-deny-ingress"))] | length >= 1'
}

@test "live: --save-dir writes a sanitized capture that replays to the same findings" {
  dir="$BATS_TEST_TMPDIR/capture"
  run_skill "$SKILL" service-connectivity.sh -n sre-svc web --from-namespace sre-svc-client --from-labels app=client --save-dir "$dir" --json
  [ "$status" -eq 1 ]
  live_ids=$(echo "$output" | jq -c '[.findings[].id] | sort')
  jq -e '.context == "redacted-context" and .synthetic == false' "$dir/meta.json"
  jq -e '.from_namespace == "sre-svc-client" and .from_labels.app == "client"' "$dir/query.json"
  ! grep -q '"uid"' "$dir/pods.json"
  run_skill "$SKILL" service-connectivity.sh --from-dir "$dir" --json
  [ "$status" -eq 1 ]
  [ "$(echo "$output" | jq -c '[.findings[].id] | sort')" = "$live_ids" ]
}
