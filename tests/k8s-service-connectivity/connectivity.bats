#!/usr/bin/env bats
# Fixture-based tests for skills/k8s-service-connectivity/scripts/service-connectivity.sh
bats_require_minimum_version 1.5.0

setup() {
  load ../helpers
  SKILL=k8s-service-connectivity
}

svc() { run_skill "$SKILL" service-connectivity.sh --from-dir "$(fixture "$SKILL" "$1")" "${@:2}"; }
evidence_has() { printf '%s' "$output" | jq -e --arg id "$1" --arg s "$2" '[.findings[] | select(.id == $id) | .evidence[] | select(contains($s))] | length > 0' >/dev/null; }

@test "healthy Service: no findings, exit 0, notes describe backends and DNS" {
  svc healthy --json
  [ "$status" -eq 0 ]
  [ "$(echo "$output" | jq '.findings | length')" -eq 0 ]
  echo "$output" | jq -e '.notes | any(test("2 matching pod\\(s\\), 2 Ready"))'
  echo "$output" | jq -e '.notes | any(test("Cluster DNS: coredns 2/2 available"))'
  assert_golden "$output" "$SKILL" healthy.json
}

@test "selector typo: zero endpoints and a near-miss suggestion" {
  svc selector-typo --json
  [ "$status" -eq 1 ]
  assert_finding "$output" svc.selector_no_match critical
  evidence_has svc.selector_no_match "2 pod(s) have app=web"
  echo "$output" | jq -e '.findings[0].next_steps[0] | startswith("Did you mean app=web?")'
  assert_golden "$output" "$SKILL" selector-typo.json
}

@test "selector typo Markdown report" {
  svc selector-typo
  [ "$status" -eq 1 ]
  [[ "$output" == *"## Service connectivity"* ]]
  assert_golden "$output" "$SKILL" selector-typo.md
}

@test "named targetPort that no container declares has no endpoints" {
  svc target-port-name --json
  [ "$status" -eq 1 ]
  assert_finding "$output" svc.target_port_unresolved critical
  evidence_has svc.target_port_unresolved "Backend containers declare: http 8080/TCP"
  evidence_has svc.target_port_unresolved "no port http"
  echo "$output" | jq -e '.findings[0].next_steps[1] | contains("\"value\":\"http\"")'
  refute_finding "$output" svc.endpoints_out_of_sync
  assert_golden "$output" "$SKILL" target-port-name.json
}

@test "numeric targetPort that no container declares is a warning" {
  svc target-port-number --json
  [ "$status" -eq 1 ]
  assert_finding "$output" svc.target_port_not_declared medium
  assert_golden "$output" "$SKILL" target-port-number.json
}

@test "no Ready pod: no ready endpoints, routed to crashloop triage" {
  svc not-ready --json
  [ "$status" -eq 1 ]
  assert_finding "$output" svc.no_ready_backends critical
  evidence_has svc.no_ready_backends "failing its readiness probe (httpGet /healthz port 8080)"
  evidence_has svc.no_ready_backends "ready=false serving=false"
  echo "$output" | jq -e '.findings[0].route_to == "k8s-crashloop-triage"'
  assert_golden "$output" "$SKILL" not-ready.json
}

@test "headless Service without Ready pods: DNS returns no addresses" {
  svc headless --json
  [ "$status" -eq 1 ]
  assert_finding "$output" svc.headless_no_ready_endpoints critical
  refute_finding "$output" svc.no_ready_backends
  assert_golden "$output" "$SKILL" headless.json
}

@test "LoadBalancer with externalTrafficPolicy Local: pending address, node gaps, one pod not Ready" {
  svc lb-local --json
  [ "$status" -eq 1 ]
  assert_finding "$output" svc.external_traffic_local medium
  evidence_has svc.external_traffic_local "Nodes without one (external traffic dropped): control-plane, worker2"
  assert_finding "$output" svc.load_balancer_pending medium
  assert_finding "$output" svc.backends_not_ready medium
  assert_golden "$output" "$SKILL" lb-local.json
}

@test "ExternalName pointing at an IP address" {
  svc external-name-ip --json
  [ "$status" -eq 1 ]
  assert_finding "$output" svc.external_name_ip high
  assert_golden "$output" "$SKILL" external-name-ip.json
}

@test "ExternalName to a host name is informational" {
  svc external-name --json
  [ "$status" -eq 0 ]
  assert_finding "$output" svc.external_name info
  evidence_has svc.external_name "targetPort are ignored"
  assert_golden "$output" "$SKILL" external-name.json
}

@test "Service without a selector or EndpointSlices" {
  svc no-selector --json
  [ "$status" -eq 1 ]
  assert_finding "$output" svc.no_selector_no_endpoints critical
  assert_golden "$output" "$SKILL" no-selector.json
}

@test "CoreDNS without available replicas" {
  svc dns-down --json
  [ "$status" -eq 1 ]
  assert_finding "$output" svc.dns_unavailable critical
  echo "$output" | jq -e '.findings[0].object == "deployment/kube-system/coredns"'
  assert_golden "$output" "$SKILL" dns-down.json
}

@test "--port that the Service does not have" {
  svc healthy --port 8080 --json
  [ "$status" -eq 1 ]
  assert_finding "$output" svc.port_not_found high
  svc healthy --port http --json
  [ "$status" -eq 0 ]
}

@test "NetworkPolicy: a client outside the allowed namespace is denied" {
  svc netpol --from-namespace batch --from-labels app=report-job --json
  [ "$status" -eq 1 ]
  assert_finding "$output" svc.netpol_denied high
  evidence_has svc.netpol_denied "allow-storefront rule 1: from any pod in namespaces with role=frontend; ports http/TCP -> the source does not match"
  evidence_has svc.netpol_denied "default-deny-ingress: no ingress rules"
  echo "$output" | jq -e '.scope == "service shop/web from namespace batch pods app=report-job"'
  assert_golden "$output" "$SKILL" netpol-denied.json
}

@test "NetworkPolicy denied Markdown report" {
  svc netpol --from-namespace batch --from-labels app=report-job
  [ "$status" -eq 1 ]
  [[ "$output" == *"--labels=app=report-job"* ]]
  assert_golden "$output" "$SKILL" netpol-denied.md
}

@test "NetworkPolicy: a namespaceSelector-only rule allows any pod in the matching namespace" {
  svc netpol --from-namespace storefront --from-labels app=storefront-ui --json
  [ "$status" -eq 0 ]
  assert_finding "$output" svc.netpol_allowed info
  evidence_has svc.netpol_allowed "-> allows"
  # Unknown pod labels do not matter when the only rule selects whole namespaces.
  svc netpol --from-namespace batch --json
  [ "$status" -eq 1 ]
  assert_finding "$output" svc.netpol_denied high
  refute_finding "$output" svc.netpol_undetermined
}

@test "NetworkPolicy without a client: isolating policies and the default deny" {
  svc netpol --json
  [ "$status" -eq 0 ]
  assert_finding "$output" svc.netpol_isolated info
  evidence_has svc.netpol_isolated "Default-deny ingress policies in shop: default-deny-ingress"
  evidence_has svc.netpol_isolated "Allowed: allow-storefront rule 1"
  assert_golden "$output" "$SKILL" netpol-isolated.json
}

@test "NetworkPolicy peers: namespace AND pod selector, endPort range" {
  svc netpol-ports --from-namespace batch --from-labels app=report-job --json
  [ "$status" -eq 0 ]
  assert_finding "$output" svc.netpol_allowed info
  evidence_has svc.netpol_allowed "allow-report-job rule 1: from pods with app=report-job in namespaces with role=batch; ports 8080-8090/TCP -> allows"
  assert_golden "$output" "$SKILL" netpol-ports-allowed.json
}

@test "NetworkPolicy ports: protocol, endPort and ipBlock make the answer undetermined" {
  svc netpol-ports --from-namespace batch --from-labels app=cleanup --json
  [ "$status" -eq 1 ]
  assert_finding "$output" svc.netpol_undetermined medium
  evidence_has svc.netpol_undetermined "allow-batch-udp rule 1: from any pod in namespaces with kubernetes.io/metadata.name=batch; ports 8080/UDP -> the port does not match"
  evidence_has svc.netpol_undetermined "allow-metrics-range rule 1: from any pod in namespaces with role=monitoring; ports 9000-9100/TCP -> neither the source nor the port matches"
  evidence_has svc.netpol_undetermined "may allow (ipBlock 198.51.100.0/24 needs IP addresses to evaluate)"
  # A podSelector-only peer means pods in the policy's own namespace.
  evidence_has svc.netpol_undetermined "allow-checkout rule 1: from pods with app=checkout in namespace shop; any port -> the source does not match"
  assert_golden "$output" "$SKILL" netpol-ports-undetermined.json
}

@test "NetworkPolicy: unknown client labels make pod-selector rules undetermined; same-namespace podSelector allows" {
  svc netpol-ports --from-namespace batch --json
  [ "$status" -eq 1 ]
  evidence_has svc.netpol_undetermined "may allow (depends on the labels of the source pod)"
  svc netpol-ports --from-labels app=checkout --json
  [ "$status" -eq 0 ]
  assert_finding "$output" svc.netpol_allowed info
  evidence_has svc.netpol_allowed "allow-checkout rule 1: from pods with app=checkout in namespace shop; any port -> allows"
}

@test "egress: the client's default-deny egress blocks DNS while egress to the backends is allowed" {
  svc egress-dns --from-namespace storefront --from-labels app=storefront-ui --json
  [ "$status" -eq 1 ]
  assert_finding "$output" svc.netpol_egress_blocks_dns high
  refute_finding "$output" svc.netpol_egress_denied
  assert_finding "$output" svc.netpol_allowed info
  evidence_has svc.netpol_egress_blocks_dns "CoreDNS pods: k8s-app=kube-dns in namespace kube-system"
  assert_golden "$output" "$SKILL" egress-dns.json
}

@test "egress: a client no egress rule selects is blocked; unknown labels are undetermined" {
  svc egress-dns --from-namespace storefront --from-labels app=cart --json
  [ "$status" -eq 1 ]
  assert_finding "$output" svc.netpol_egress_denied high
  assert_finding "$output" svc.netpol_egress_blocks_dns high
  svc egress-dns --from-namespace storefront --json
  [ "$status" -eq 1 ]
  assert_finding "$output" svc.netpol_undetermined medium
  evidence_has svc.netpol_undetermined "[applies only if the source pod matches app=storefront-ui]"
}

@test "default deny without a client blocks all ingress; same-namespace client is denied both ways" {
  svc default-deny --json
  [ "$status" -eq 1 ]
  assert_finding "$output" svc.netpol_blocks_all_ingress high
  assert_golden "$output" "$SKILL" default-deny.json
  svc default-deny --from-labels app=web --json
  [ "$status" -eq 1 ]
  assert_finding "$output" svc.netpol_denied high
  assert_finding "$output" svc.netpol_egress_denied high
  assert_finding "$output" svc.netpol_egress_blocks_dns high
}

@test "--save-dir is refused in replay; saved query replays with the same client" {
  dir="$BATS_TEST_TMPDIR/capture"
  mkdir -p "$dir"
  cp "$(fixture "$SKILL" netpol)"/*.json "$dir/"
  printf '%s\n' '{"service":"web","namespace":"shop","port":null,"from_namespace":"batch","from_labels":{"app":"report-job"}}' >"$dir/query.json"
  run_skill "$SKILL" service-connectivity.sh --from-dir "$dir" --json
  [ "$status" -eq 1 ]
  assert_finding "$output" svc.netpol_denied high
  run_skill "$SKILL" service-connectivity.sh --from-dir "$dir" --from-namespace storefront --json
  [ "$status" -eq 0 ]
  assert_finding "$output" svc.netpol_allowed info
  run_skill "$SKILL" service-connectivity.sh --from-dir "$dir" --save-dir "$BATS_TEST_TMPDIR/out"
  [ "$status" -eq 2 ]
}

@test "usage errors exit 2" {
  run_skill "$SKILL" service-connectivity.sh
  [ "$status" -eq 2 ]
  run_skill "$SKILL" service-connectivity.sh -n shop
  [ "$status" -eq 2 ]
  run_skill "$SKILL" service-connectivity.sh -n shop web --bogus
  [ "$status" -eq 2 ]
  run_skill "$SKILL" service-connectivity.sh -n shop web other
  [ "$status" -eq 2 ]
  run_skill "$SKILL" service-connectivity.sh -n shop web --from-labels app
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"K=V pairs"* ]]
  run_skill "$SKILL" service-connectivity.sh -n shop web --from-labels 'app!=web'
  [ "$status" -eq 2 ]
  run_skill "$SKILL" service-connectivity.sh -A web
  [ "$status" -eq 2 ]
  run_skill "$SKILL" service-connectivity.sh --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage: service-connectivity.sh"* ]]
}
