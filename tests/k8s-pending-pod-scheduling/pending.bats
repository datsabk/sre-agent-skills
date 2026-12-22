#!/usr/bin/env bats
# Fixture-based tests for skills/k8s-pending-pod-scheduling/scripts/pending-pods.sh
bats_require_minimum_version 1.5.0

setup() {
  load ../helpers
  SKILL=k8s-pending-pod-scheduling
}

pending() { run_skill "$SKILL" pending-pods.sh --from-dir "$(fixture "$SKILL" "$1")" "${@:2}"; }
evidence_of() { echo "$output" | jq -r --arg id "$1" '.findings[] | select(.id == $id) | .evidence[]'; }

@test "healthy namespace: no findings, exit 0" {
  pending healthy --json
  [ "$status" -eq 0 ]
  [ "$(echo "$output" | jq '.findings | length')" -eq 0 ]
  echo "$output" | jq -e '[.notes[] | select(contains("No Pending pods"))] | length == 1'
  assert_golden "$output" "$SKILL" healthy.json
}

@test "insufficient CPU: message parsed, capacity cross-checked, control-plane taint folded in, autoscaler event" {
  pending insufficient-cpu --json
  [ "$status" -eq 1 ]
  assert_finding "$output" pending.insufficient_resources high
  assert_finding "$output" pending.autoscaler_no_scale_up medium
  refute_finding "$output" pending.untolerated_taint
  evidence_of pending.insufficient_resources | grep -qxF '2 node(s): Insufficient cpu'
  evidence_of pending.insufficient_resources | grep -qxF 'Pod requests 6 CPU / 512Mi'
  evidence_of pending.insufficient_resources | grep -qF 'exceeds the allocatable resources of every node (largest: 4 CPU / 16Gi)'
  evidence_of pending.insufficient_resources | grep -qxF 'Computed for worker-2: resources: Insufficient cpu (free 1.5, needs 6)'
  # The preemption tail is not parsed as a reason, only reported with the priority.
  ! evidence_of pending.insufficient_resources | grep -q '^[0-9] node(s): .*Preemption'
  evidence_of pending.insufficient_resources | grep -qF 'Priority: 0 (no PriorityClass)'
  echo "$output" | jq -e '[.findings[] | select(.id == "pending.insufficient_resources") | .title] == ["No node has enough free cpu for the pod'"'"'s requests"]'
  assert_golden "$output" "$SKILL" insufficient-cpu.json
}

@test "insufficient CPU Markdown report" {
  pending insufficient-cpu
  [ "$status" -eq 1 ]
  [[ "$output" == *"## Pending pod scheduling"* ]]
  assert_golden "$output" "$SKILL" insufficient-cpu.md
}

@test "nodeSelector and required node affinity that match no node (new taint message format)" {
  pending node-selector --json
  [ "$status" -eq 1 ]
  [ "$(echo "$output" | jq '[.findings[] | select(.id == "pending.node_selector_mismatch")] | length')" -eq 2 ]
  refute_finding "$output" pending.untolerated_taint
  evidence_of pending.node_selector_mismatch | grep -qxF 'nodeSelector disktype=ssd: 0 node(s) match; values on nodes: hdd'
  evidence_of pending.node_selector_mismatch | grep -qxF 'Required node affinity term: topology.kubernetes.io/zone In [zone-c]'
  assert_golden "$output" "$SKILL" node-selector.json
}

@test "volumes: missing StorageClass, missing claim, unbindable WaitForFirstConsumer claim" {
  pending pvc --json
  [ "$status" -eq 1 ]
  echo "$output" | jq -e '[.findings[] | {id, object}] == [
    {"id": "pending.storageclass_missing", "object": "pod/shop/orders-db-0"},
    {"id": "pending.pvc_not_found", "object": "pod/shop/reports-6b7c8d9e0-z9x8c"},
    {"id": "pending.pvc_unbound", "object": "pod/shop/search-0"}]'
  evidence_of pending.storageclass_missing | grep -qF 'ProvisioningFailed: storageclass.storage.k8s.io "fast-ssd" not found'
  evidence_of pending.storageclass_missing | grep -qxF 'StorageClasses in the cluster: standard'
  evidence_of pending.pvc_unbound | grep -qxF "2 node(s): node(s) didn't find available persistent volumes to bind"
  assert_golden "$output" "$SKILL" pvc.json
}

@test "mixed: scheduling gates, non-control-plane taint, hostPort, topology spread, scheduled but not started" {
  pending mixed --json
  [ "$status" -eq 1 ]
  assert_finding "$output" pending.scheduling_gated medium
  assert_finding "$output" pending.host_port_conflict high
  assert_finding "$output" pending.topology_spread high
  assert_finding "$output" pending.untolerated_taint high
  assert_finding "$output" pending.scheduled_not_started medium
  echo "$output" | jq -e '[.findings[] | select(.id == "pending.scheduled_not_started") | .route_to] == ["k8s-crashloop-triage"]'
  evidence_of pending.host_port_conflict | grep -qxF 'Used on worker-1 by shop/edge-proxy-old-4e5f6'
  evidence_of pending.untolerated_taint | grep -qxF 'Node worker-2: dedicated=gpu:NoSchedule'
  evidence_of pending.topology_spread | grep -qF 'nodes without the label: control-plane, worker-1, worker-2'
  assert_golden "$output" "$SKILL" mixed.json
}

@test "pods never created: quota exceeded (latest event wins over the stale condition) and LimitRange rejection" {
  pending quota --json
  [ "$status" -eq 1 ]
  echo "$output" | jq -e '[.findings[] | {id, object}] == [
    {"id": "pending.quota_exceeded", "object": "deployment/shop/web"},
    {"id": "pending.limitrange_rejected", "object": "deployment/shop/worker"}]'
  evidence_of pending.quota_exceeded | grep -qxF 'ReplicaSet web-5d7f8b9c6: 1 of 3 pod(s) exist'
  evidence_of pending.quota_exceeded | grep -qxF 'ResourceQuota pod-count: pods 1/1'
  evidence_of pending.limitrange_rejected | grep -qF 'maximum cpu usage per Container is 500m, but limit is 1'
  assert_golden "$output" "$SKILL" quota.json
}

@test "quota Markdown report" {
  pending quota
  [ "$status" -eq 1 ]
  assert_golden "$output" "$SKILL" quota.md
}

@test "usage errors exit 2" {
  run_skill "$SKILL" pending-pods.sh
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"-n NAMESPACE is required"* ]]
  run_skill "$SKILL" pending-pods.sh -A
  [ "$status" -eq 2 ]
  run_skill "$SKILL" pending-pods.sh -n shop --bogus
  [ "$status" -eq 2 ]
}

@test "--help exits 0" {
  run_skill "$SKILL" pending-pods.sh --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage: pending-pods.sh -n NAMESPACE [POD...]"* ]]
}
