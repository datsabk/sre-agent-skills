#!/usr/bin/env bats
# Fixture-based tests for skills/k8s-pdb-drain-readiness/scripts/drain-readiness.sh
bats_require_minimum_version 1.5.0

setup() {
  load ../helpers
  SKILL=k8s-pdb-drain-readiness
}

drain() { run_skill "$SKILL" drain-readiness.sh --from-dir "$(fixture "$SKILL" "$1")" "${@:2}"; }
verdict_steps() { echo "$output" | jq -r --arg n "$1" '.findings[] | select(.id == "drain.verdict" and .object == "node/\($n)") | .next_steps[]'; }

@test "healthy node: READY verdict only, exit 0, drain needs only --ignore-daemonsets" {
  drain healthy --json
  [ "$status" -eq 0 ]
  assert_finding "$output" drain.verdict info
  [ "$(echo "$output" | jq '[.findings[] | select(.severity != "info")] | length')" -eq 0 ]
  verdict_steps worker-1 | grep -qF 'Proposed (HUMAN-RUN): kubectl cordon worker-1 && kubectl drain worker-1 --ignore-daemonsets. Blast radius: evicts 1 pod(s)'
  verdict_steps worker-1 | grep -qF 'Rollback: kubectl uncordon worker-1'
  ! verdict_steps worker-1 | grep -q -- '--force'
  echo "$output" | jq -e '[.findings[0].evidence[] | select(contains("1 DaemonSet pod(s) left in place") and contains("1 finished"))] | length == 1'
  assert_golden "$output" "$SKILL" healthy.json
}

@test "all nodes: one verdict per node, static pods skipped, PDB pacing is informational" {
  drain healthy --all-nodes --json
  [ "$status" -eq 0 ]
  [ "$(echo "$output" | jq -c '[.findings[] | select(.id == "drain.verdict") | .object]')" = '["node/control-plane","node/worker-1","node/worker-2"]' ]
  assert_finding "$output" drain.pdb_wait info
  echo "$output" | jq -e '.scope == "all 3 nodes"'
  echo "$output" | jq -e '[.findings[] | select(.object == "node/control-plane") | .evidence[] | select(contains("1 static pod(s) skipped"))] | length == 1'
  assert_golden "$output" "$SKILL" healthy-all-nodes.json
}

@test "PDB with zero disruptions, overlapping PDBs and an empty selector block the drain" {
  drain pdb-blocked --json
  [ "$status" -eq 1 ]
  assert_finding "$output" drain.pdb_blocks high
  assert_finding "$output" drain.multiple_pdbs high
  assert_finding "$output" drain.verdict high
  echo "$output" | jq -e '[.findings[] | select(.id == "drain.pdb_blocks") | .object] == ["pod/shop/checkout-7f9c6d5b8-q8w7e", "pod/batch/nightly-5c4b3a2d1-d2f3g"]'
  echo "$output" | jq -e '[.findings[] | select(.id == "drain.pdb_blocks" and .object == "pod/batch/nightly-5c4b3a2d1-d2f3g") | .evidence[] | select(contains("{} (every pod in the namespace)"))] | length == 1'
  echo "$output" | jq -e '[.findings[] | select(.id == "drain.pdb_blocks" and (.object | contains("checkout"))) | .next_steps[] | select(contains("kubectl scale deployment/checkout -n shop --replicas=2"))] | length == 1'
  echo "$output" | jq -e '[.findings[] | select(.id == "drain.multiple_pdbs") | .title] == ["Pod is selected by 2 PodDisruptionBudgets, so the eviction API refuses to evict it"]'
  # A PDB without a selector selects nothing (policy/v1), so legacy-pdb is never mentioned.
  ! echo "$output" | grep -q legacy-pdb
  refute_finding "$output" drain.single_replica
  echo "$output" | jq -e '[.findings[] | select(.id == "drain.verdict") | .title] == ["BLOCKED: draining worker-1 would not complete"]'
  assert_golden "$output" "$SKILL" pdb-blocked.json
}

@test "pdb-blocked Markdown report" {
  drain pdb-blocked
  [ "$status" -eq 1 ]
  [[ "$output" == *"## Drain readiness"* ]]
  [[ "$output" == *"**4 problem(s) found.**"* ]]
  assert_golden "$output" "$SKILL" pdb-blocked.md
}

@test "not-Ready pods: IfHealthyBudget blocks, AlwaysAllow lets the eviction through" {
  drain unhealthy-pods --json
  [ "$status" -eq 1 ]
  echo "$output" | jq -e '[.findings[] | select(.id == "drain.pdb_blocks") | .object] == ["pod/shop/inventory-8d7c6b5a4-m1n2b"]'
  echo "$output" | jq -e '[.findings[] | select(.id == "drain.pdb_blocks") | .route_to] == ["k8s-crashloop-triage"]'
  echo "$output" | jq -e '[.findings[] | select(.id == "drain.pdb_blocks") | .evidence[] | select(contains("1 < 2"))] | length == 1'
  echo "$output" | jq -e '[.findings[] | select(.id == "drain.unhealthy_pod_policy") | {object, severity}] == [{"object": "pod/shop/search-9e8f7a6b5-j7h8g", "severity": "info"}]'
  assert_golden "$output" "$SKILL" unhealthy-pods.json
}

@test "risky node: unmanaged pod, emptyDir, local PV, single replica and long grace period" {
  drain risky --json
  [ "$status" -eq 1 ]
  assert_finding "$output" drain.unmanaged_pod medium
  assert_finding "$output" drain.emptydir_data low
  assert_finding "$output" drain.local_pv medium
  assert_finding "$output" drain.single_replica medium
  assert_finding "$output" drain.long_grace_period low
  assert_finding "$output" drain.verdict medium
  refute_finding "$output" drain.pdb_blocks
  echo "$output" | jq -e '[.findings[] | select(.id == "drain.unmanaged_pod") | .object] == ["pod/shop/debug-shell"]'
  echo "$output" | jq -e '[.findings[] | select(.id == "drain.local_pv") | .evidence[0]] == ["PersistentVolume local-pv-worker-1 (local volume /mnt/disks/ssd1) for claim data-orders-db-0"]'
  echo "$output" | jq -e '[.findings[] | select(.id == "drain.emptydir_data") | .evidence[0]] == ["emptyDir volumes: scratch, cache"]'
  verdict_steps worker-1 | grep -qF 'kubectl drain worker-1 --ignore-daemonsets --delete-emptydir-data --force.'
  verdict_steps worker-1 | grep -qF 'deletes 1 unmanaged pod(s) for good (shop/debug-shell)'
  assert_golden "$output" "$SKILL" risky.json
}

@test "risky Markdown report" {
  drain risky
  [ "$status" -eq 1 ]
  [[ "$output" == *"RISKY: draining worker-1 completes but disrupts workloads or deletes data"* ]]
  assert_golden "$output" "$SKILL" risky.md
}

@test "capacity: pinned replicas stall the PDB, oversized pods do not fit, cordoned nodes are excluded" {
  drain capacity --json
  [ "$status" -eq 1 ]
  assert_finding "$output" drain.pdb_stall high
  assert_finding "$output" drain.pdb_wait info
  assert_finding "$output" drain.no_eligible_node medium
  assert_finding "$output" drain.insufficient_capacity medium
  echo "$output" | jq -e '[.findings[] | select(.id == "drain.pdb_stall") | .object] == ["pdb/shop/reports-pdb"]'
  echo "$output" | jq -e '[.findings[] | select(.id == "drain.pdb_wait") | .object] == ["pdb/shop/api-pdb"]'
  echo "$output" | jq -e '[.findings[] | select(.id == "drain.insufficient_capacity") | .evidence[] | select(startswith("Does not fit"))] | length == 2'
  echo "$output" | jq -e '[.findings[] | select(.id == "drain.insufficient_capacity") | .evidence[] | select(contains("worker-2 1 CPU / 8Gi"))] | length == 1'
  ! echo "$output" | jq -r '.findings[] | select(.id == "drain.insufficient_capacity") | .evidence[]' | grep -q worker-3
  assert_golden "$output" "$SKILL" capacity.json
}

@test "usage errors exit 2" {
  run_skill "$SKILL" drain-readiness.sh
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"pass --node NODE or --all-nodes"* ]]
  run_skill "$SKILL" drain-readiness.sh --node worker-1 --all-nodes
  [ "$status" -eq 2 ]
  run_skill "$SKILL" drain-readiness.sh -n shop --node worker-1
  [ "$status" -eq 2 ]
  run_skill "$SKILL" drain-readiness.sh --node worker-1 --bogus
  [ "$status" -eq 2 ]
  drain healthy --node worker-9
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"node(s) not found: worker-9"* ]]
}

@test "--help exits 0" {
  run_skill "$SKILL" drain-readiness.sh --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage: drain-readiness.sh (--node NODE... | --all-nodes)"* ]]
}
