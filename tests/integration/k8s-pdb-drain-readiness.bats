#!/usr/bin/env bats
# Live tests: k8s-pdb-drain-readiness against its kind scenario (nothing is drained).
bats_require_minimum_version 1.5.0

setup_file() {
  load integration_helpers
  bash "$BATS_TEST_DIRNAME/../../scenarios/k8s-pdb-drain-readiness/wait.sh"
}

setup() {
  load ../helpers
  SKILL=k8s-pdb-drain-readiness
  NODE=sre-agent-skills-worker
}

# ids_for PREFIX -> finding ids whose object starts with PREFIX (sorted, unique).
ids_for() { echo "$output" | jq -c --arg p "$1" '[.findings[] | select(.object | startswith($p)) | .id] | unique'; }

@test "live: the worker is BLOCKED by the single-replica PDB" {
  run_skill "$SKILL" drain-readiness.sh --node "$NODE" --json
  [ "$status" -eq 1 ]
  echo "$output" | jq -e --arg n "node/$NODE" '[.findings[] | select(.id == "drain.verdict" and .object == $n) | .severity] == ["high"]'
  echo "$output" | jq -e '[.findings[] | select(.id == "drain.pdb_blocks" and (.object | startswith("pod/sre-drain/solo-")))] | length == 1'
  # pair's budget allows one eviction, so it does not block on its own.
  echo "$output" | jq -e '[.findings[] | select(.id == "drain.pdb_blocks" and (.object | startswith("pod/sre-drain/pair-")))] | length == 0'
}

@test "live: bare pod, emptyDir and pinned replicas are reported" {
  run_skill "$SKILL" drain-readiness.sh --node "$NODE" --json
  [ "$status" -eq 1 ]
  [[ "$(ids_for pod/sre-drain/orphan)" == *'"drain.unmanaged_pod"'* ]]
  [[ "$(ids_for pod/sre-drain/scratch-)" == *'"drain.emptydir_data"'* ]]
  [[ "$(ids_for pod/sre-drain/scratch-)" == *'"drain.no_eligible_node"'* ]]
  # Both pair pods are pinned to the worker: after one eviction the drain would wait forever.
  echo "$output" | jq -e '[.findings[] | select(.id == "drain.pdb_stall" and .object == "pdb/sre-drain/pair")] | length == 1'
}

@test "live: the proposed drain command has exactly the needed flags and an uncordon rollback" {
  run_skill "$SKILL" drain-readiness.sh --node "$NODE" --json
  [ "$status" -eq 1 ]
  steps=$(echo "$output" | jq -r --arg n "node/$NODE" '.findings[] | select(.id == "drain.verdict" and .object == $n) | .next_steps[]')
  [[ "$steps" == *"kubectl drain $NODE --ignore-daemonsets --delete-emptydir-data --force."* ]]
  [[ "$steps" == *"Rollback: kubectl uncordon $NODE"* ]]
}

@test "live: other nodes do not carry the scenario's findings" {
  run_skill "$SKILL" drain-readiness.sh --node sre-agent-skills-worker2 --json
  [ "$status" -le 1 ]
  [ "$(echo "$output" | jq '[.findings[] | select(.object | startswith("pod/sre-drain/"))] | length')" -eq 0 ]
  echo "$output" | jq -e '[.findings[] | select(.id == "drain.verdict")] | length == 1'
}

@test "live: --all-nodes gives one verdict per node" {
  run_skill "$SKILL" drain-readiness.sh --all-nodes --json
  [ "$status" -eq 1 ]
  [ "$(echo "$output" | jq '[.findings[] | select(.id == "drain.verdict")] | length')" -eq 3 ]
}

@test "live: --save-dir writes a sanitized capture that replays to the same findings" {
  dir="$BATS_TEST_TMPDIR/capture"
  run_skill "$SKILL" drain-readiness.sh --node "$NODE" --save-dir "$dir" --json
  [ "$status" -eq 1 ]
  live_ids=$(echo "$output" | jq -c '[.findings[].id] | sort')
  jq -e '.context == "redacted-context" and .synthetic == false' "$dir/meta.json"
  jq -e --arg n "$NODE" '.targets == [$n]' "$dir/drain_scope.json"
  ! grep -q '"uid"' "$dir/node_pods.json"
  run_skill "$SKILL" drain-readiness.sh --from-dir "$dir" --json
  [ "$status" -eq 1 ]
  [ "$(echo "$output" | jq -c '[.findings[].id] | sort')" = "$live_ids" ]
}
