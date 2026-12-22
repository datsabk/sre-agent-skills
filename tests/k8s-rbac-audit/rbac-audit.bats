#!/usr/bin/env bats
# Fixture-based tests for skills/k8s-rbac-audit/scripts/rbac-audit.sh
bats_require_minimum_version 1.5.0

setup() {
  load ../helpers
  SKILL=k8s-rbac-audit
}

audit() { run_skill "$SKILL" rbac-audit.sh --from-dir "$(fixture "$SKILL" "$1")" "${@:2}"; }

# finding_field JSON ID OBJECT FILTER -> FILTER applied to the matching finding
finding_field() {
  printf '%s' "$1" | jq -e --arg id "$2" --arg o "$3" "[.findings[] | select(.id == \$id and .object == \$o)] | .[0] | $4"
}

@test "healthy cluster: no findings, exit 0, built-in findings counted in notes" {
  audit healthy --json
  [ "$status" -eq 0 ]
  [ "$(echo "$output" | jq '.findings | length')" -eq 0 ]
  echo "$output" | jq -e '.notes[1] | startswith("6 finding(s) about built-in identities")'
  assert_golden "$output" "$SKILL" healthy.json
}

@test "--include-system shows the built-in findings with their real severities" {
  audit healthy --json --include-system
  [ "$status" -eq 1 ]
  assert_finding "$output" rbac.cluster_admin critical
  finding_field "$output" rbac.cluster_admin group/system:masters '.severity == "critical"'
  finding_field "$output" rbac.wildcard user/system:kube-controller-manager '.evidence[0] | contains("list,watch on * [*]")'
  finding_field "$output" rbac.anonymous_access group/system:unauthenticated '.severity == "low"'
  refute_finding "$output" rbac.pod_privileged_token
  assert_golden "$output" "$SKILL" healthy-include-system.json
}

@test "scenario: every sre-rbac problem is found" {
  audit scenario --json
  [ "$status" -eq 1 ]
  finding_field "$output" rbac.cluster_admin serviceaccount/sre-rbac/deployer '.severity == "critical"'
  finding_field "$output" rbac.cluster_admin serviceaccount/sre-rbac/deployer '.evidence[0] == "ClusterRoleBinding sre-rbac-deployer-admin -> ClusterRole cluster-admin (all namespaces)"'
  finding_field "$output" rbac.wildcard serviceaccount/sre-rbac/ops '.severity == "high" and (.evidence[0] | endswith(": * on * [*]"))'
  finding_field "$output" rbac.escalation_verbs serviceaccount/sre-rbac/ops '.title | contains("(bind, escalate)")'
  finding_field "$output" rbac.secrets_read serviceaccount/sre-rbac/reader '.severity == "medium" and (.evidence[0] | contains("get, list secrets"))'
  finding_field "$output" rbac.dangling_subject rolebinding/sre-rbac/ghost '.evidence[0] == "Missing subject(s): ServiceAccount sre-rbac/ghost"'
  finding_field "$output" rbac.pod_privileged_token pod/sre-rbac/uses-deployer '.severity == "critical" and (.evidence[1] | contains("kube-api-access-h5d2c"))'
  # cluster-admin and full wildcards imply the narrower checks; they are not repeated.
  [ "$(echo "$output" | jq '[.findings[] | select(.object == "serviceaccount/sre-rbac/deployer" or .object == "serviceaccount/sre-rbac/ops")] | length')" -eq 3 ]
  # kubeadm's admin group is built-in, like system:masters.
  [ "$(echo "$output" | jq '[.findings[] | select(.object == "group/kubeadm:cluster-admins")] | length')" -eq 0 ]
  assert_golden "$output" "$SKILL" scenario.json
}

@test "scenario Markdown report" {
  audit scenario
  [ "$status" -eq 1 ]
  [[ "$output" == *"## RBAC audit"* ]]
  [[ "$output" == *"**6 problem(s) found.**"* ]]
  assert_golden "$output" "$SKILL" scenario.md
}

@test "-n limits the audit to the namespace and counts what it leaves out" {
  audit risky --json -n shop
  [ "$status" -eq 1 ]
  [ "$(echo "$output" | jq '[.findings[].object | select(test("ops-tools|kube-system|monitoring|sre-oncall|system:"))] | length')" -eq 0 ]
  assert_finding "$output" rbac.default_sa_bound medium
  echo "$output" | jq -e '[.notes[] | select(test("^[0-9]+ finding\\(s\\) outside namespace shop are not shown"))] | length == 1'
  assert_golden "$output" "$SKILL" risky-shop.json
}

@test "who-can get secrets -n sre-rbac lists reader, deployer, ops and the missing ghost" {
  audit scenario --who-can get secrets -n sre-rbac --json
  [ "$status" -eq 0 ]
  assert_finding "$output" rbac.who_can info
  [ "$(echo "$output" | jq -c '[.findings[].object]')" = '["serviceaccount/sre-rbac/deployer","serviceaccount/sre-rbac/ghost","serviceaccount/sre-rbac/ops","serviceaccount/sre-rbac/reader"]' ]
  finding_field "$output" rbac.who_can serviceaccount/sre-rbac/ghost '.title | endswith("(the ServiceAccount does not exist yet)")'
  finding_field "$output" rbac.who_can serviceaccount/sre-rbac/deployer '.evidence[0] | startswith("ClusterRoleBinding sre-rbac-deployer-admin -> ClusterRole cluster-admin")'
  echo "$output" | jq -e '.notes[1] | startswith("3 built-in subject(s)")'
  assert_golden "$output" "$SKILL" scenario-who-can-secrets.json
}

@test "who-can Markdown report" {
  audit scenario --who-can get secrets -n sre-rbac
  [ "$status" -eq 0 ]
  [[ "$output" == *"## RBAC who-can: get secrets"* ]]
  assert_golden "$output" "$SKILL" scenario-who-can-secrets.md
}

@test "who-can honours resourceNames, aggregated ClusterRoles and RoleBinding scope" {
  audit risky --who-can get secrets --json
  [ "$status" -eq 0 ]
  finding_field "$output" rbac.who_can serviceaccount/shop/checkout '.title | endswith("in namespace shop (only checkout-tls)")'
  finding_field "$output" rbac.who_can group/sre-oncall '.evidence[0] | contains("ClusterRole monitoring (all namespaces): get,list on secrets [core]")'
  finding_field "$output" rbac.who_can serviceaccount/ops-tools/secret-sync '.title | endswith("in all namespaces")'
  assert_golden "$output" "$SKILL" risky-who-can-secrets.json
}

@test "who-can: resourceNames never restrict create, and resources map to their API group" {
  audit risky --who-can create pods -n shop --json
  [ "$status" -eq 0 ]
  [ "$(echo "$output" | jq -c '[.findings[].object]')" = '["serviceaccount/shop/default"]' ]
  audit risky --who-can create deployments -n kube-system --json
  [ "$(echo "$output" | jq -c '[.findings[].object]')" = '["user/deploy-bot@example.com"]' ]
  echo "$output" | jq -e '[.notes[] | select(contains("Resolved deployments to API group apps"))] | length == 1'
  audit risky --who-can get nodes/proxy --json
  [ "$(echo "$output" | jq -c '[.findings[].object]')" = '["group/monitoring"]' ]
  audit risky --who-can get widgets --json
  echo "$output" | jq -e '[.notes[] | select(contains("not in the built-in table"))] | length == 1'
  audit risky --who-can list deployments.apps --subject User:platform@example.com --json
  [ "$(echo "$output" | jq '.findings | length')" -eq 0 ]
}

@test "risky cluster: every remaining finding type, severity and evidence" {
  audit risky --json
  [ "$status" -eq 1 ]
  finding_field "$output" rbac.anonymous_access group/system:unauthenticated '.severity == "critical"'
  finding_field "$output" rbac.anonymous_access group/system:authenticated '.severity == "high"'
  finding_field "$output" rbac.default_sa_bound serviceaccount/shop/default '.severity == "medium"'
  finding_field "$output" rbac.escalation_verbs serviceaccount/shop/default '.title | contains("(impersonate)")'
  finding_field "$output" rbac.escalation_verbs user/support@example.com '.severity == "high"'
  finding_field "$output" rbac.pod_exec serviceaccount/shop/default '.severity == "high"'
  finding_field "$output" rbac.pod_exec user/dev@example.com '.severity == "medium" and (.evidence[0] | contains("WebSockets"))'
  finding_field "$output" rbac.token_create serviceaccount/shop/default '.severity == "high"'
  finding_field "$output" rbac.token_create user/ci-bot '.severity == "medium" and (.evidence[0] | contains("(only ci-runner)"))'
  finding_field "$output" rbac.nodes_proxy group/monitoring '.evidence[0] | endswith(": get nodes/proxy")'
  finding_field "$output" rbac.kube_system_workloads user/deploy-bot@example.com '.evidence[0] | contains("create deployments, daemonsets")'
  finding_field "$output" rbac.secrets_read serviceaccount/ops-tools/secret-sync '.severity == "high"'
  finding_field "$output" rbac.secrets_read serviceaccount/shop/checkout '.severity == "low" and (.title | endswith("(only named Secrets)"))'
  finding_field "$output" rbac.secrets_read group/sre-oncall '.severity == "high"'
  finding_field "$output" rbac.wildcard user/platform@example.com '.severity == "high"'
  finding_field "$output" rbac.dangling_role rolebinding/shop/legacy-reader '.severity == "low"'
  # The built-in edit role is never proposed for editing.
  finding_field "$output" rbac.secrets_read serviceaccount/shop/default '[.next_steps[] | select(contains("ClusterRole edit is a built-in default role"))] | length == 1'
  echo "$output" | jq -e '[.notes[] | select(contains("resolved from their aggregationRule selectors: monitoring"))] | length == 1'
  assert_golden "$output" "$SKILL" risky.json
}

@test "mounted tokens: inherited group grants count, opted-out pods and low-risk accounts do not" {
  audit risky --json
  finding_field "$output" rbac.pod_privileged_token deployment/ops-tools/secret-sync '.evidence[0] | contains("2 more") | not'
  finding_field "$output" rbac.pod_privileged_token pod/ops-tools/report-runner '.evidence[2] | contains("Group system:serviceaccounts:ops-tools")'
  finding_field "$output" rbac.pod_privileged_token deployment/shop/web '.severity == "high"'
  [ "$(echo "$output" | jq '[.findings[] | select(.id == "rbac.pod_privileged_token") | .object] | map(select(test("cleanup|checkout|kube-system"))) | length')" -eq 0 ]
}

@test "--subject lists everything a subject is granted" {
  audit scenario --subject ServiceAccount:ops:sre-rbac --json
  [ "$status" -eq 1 ]
  [ "$(echo "$output" | jq -c '[.findings[].id] | sort')" = '["rbac.escalation_verbs","rbac.subject_permissions","rbac.wildcard"]' ]
  finding_field "$output" rbac.subject_permissions serviceaccount/sre-rbac/ops '.title == "ServiceAccount sre-rbac/ops is named in 2 binding(s)"'
  audit scenario --subject sa:deployer -n sre-rbac --json
  [ "$(echo "$output" | jq -c '[.findings[].id] | sort')" = '["rbac.cluster_admin","rbac.pod_privileged_token","rbac.subject_permissions"]' ]
  # An explicitly requested built-in subject is shown.
  audit scenario --subject Group:system:masters --json
  assert_finding "$output" rbac.cluster_admin critical
  assert_golden "$output" "$SKILL" scenario-subject-masters.json
}

@test "live mode never passes Secrets to kubectl, even for --who-can get secrets" {
  FAKEBIN="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$FAKEBIN"
  cat >"$FAKEBIN/kubectl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$BATS_TEST_TMPDIR/kubectl.log"
case "$*" in
  *"config current-context"*) echo kind-test ;;
  *) cat "$FIXTURE/$2.json" ;;
esac
EOF
  chmod +x "$FAKEBIN/kubectl"
  export FIXTURE BATS_TEST_TMPDIR PATH="$FAKEBIN:$PATH"
  FIXTURE="$(fixture "$SKILL" scenario)"
  run_skill "$SKILL" rbac-audit.sh --who-can get secrets -n sre-rbac --json
  [ "$status" -eq 0 ]
  [ "$(echo "$output" | jq '.findings | length')" -eq 4 ]
  [ "$(grep -ci secret "$BATS_TEST_TMPDIR/kubectl.log" || true)" -eq 0 ]
  grep -qx 'get rolebindings -A -o json' "$BATS_TEST_TMPDIR/kubectl.log"
  grep -qx 'get pods -n sre-rbac -o json' "$BATS_TEST_TMPDIR/kubectl.log"
}

@test "usage errors exit 2" {
  run_skill "$SKILL" rbac-audit.sh --who-can get
  [ "$status" -eq 2 ]
  run_skill "$SKILL" rbac-audit.sh --who-can 'get;' secrets
  [ "$status" -eq 2 ]
  run_skill "$SKILL" rbac-audit.sh --who-can get 'pods/exec/x'
  [ "$status" -eq 2 ]
  run_skill "$SKILL" rbac-audit.sh --subject deployer
  [ "$status" -eq 2 ]
  run_skill "$SKILL" rbac-audit.sh --subject ServiceAccount:deployer
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"needs a namespace"* ]]
  run_skill "$SKILL" rbac-audit.sh --subject Robot:r2
  [ "$status" -eq 2 ]
  run_skill "$SKILL" rbac-audit.sh -n shop -A
  [ "$status" -eq 2 ]
  run_skill "$SKILL" rbac-audit.sh --bogus
  [ "$status" -eq 2 ]
  run_skill "$SKILL" rbac-audit.sh --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage: rbac-audit.sh"* ]]
}
