#!/usr/bin/env bats
# Fixture-based tests for skills/k8s-node-pressure/scripts/node-pressure.sh
bats_require_minimum_version 1.5.0

setup() {
  load ../helpers
  SKILL=k8s-node-pressure
}

pressure() { run_skill "$SKILL" node-pressure.sh --from-dir "$(fixture "$SKILL" "$1")" "${@:2}"; }

# copy_fixture NAME -> a writable copy of a fixture in $BATS_TEST_TMPDIR (echoes the path)
copy_fixture() {
  local dir="$BATS_TEST_TMPDIR/$1"
  cp -R "$(fixture "$SKILL" "$1")" "$dir"
  printf '%s' "$dir"
}

# edit DIR CAPTURE JQ-FILTER -> rewrite DIR/CAPTURE.json in place
edit() {
  jq "$3" "$1/$2.json" >"$1/$2.json.new"
  mv "$1/$2.json.new" "$1/$2.json"
}

@test "healthy cluster: no findings, exit 0, control-plane taint is not a problem" {
  pressure healthy --json
  [ "$status" -eq 0 ]
  [ "$(echo "$output" | jq '.findings | length')" -eq 0 ]
  echo "$output" | jq -e '[.notes[] | select(contains("node-role.kubernetes.io/control-plane:NoSchedule on control-plane-1 is expected"))] | length == 1'
  echo "$output" | jq -e '[.notes[] | select(startswith("node/worker-1: Ready, kubelet v1.37.0, 4 pod(s) of 110; CPU requests 550m (14%)"))] | length == 1'
  echo "$output" | jq -e '[.notes[] | select(contains("No NotReady nodes"))] | length == 1'
  echo "$output" | jq -e '.scope == "all nodes" and .gaps == []'
  assert_golden "$output" "$SKILL" healthy.json
}

@test "NotReady: Unknown with a stale heartbeat, False with a CNI message, and a flapping node" {
  pressure not-ready --json
  [ "$status" -eq 1 ]
  assert_finding "$output" node.unreachable critical
  assert_finding "$output" node.not_ready critical
  assert_finding "$output" node.ready_flapping medium
  refute_finding "$output" node.stale_condition_taint
  echo "$output" | jq -e '[.findings[] | select(.id == "node.unreachable") | .object] == ["node/worker-1"]'
  echo "$output" | jq -e '[.findings[] | select(.id == "node.unreachable") | .evidence[] | select(startswith("Last heartbeat 9m ago"))] | length == 1'
  echo "$output" | jq -e '[.findings[] | select(.id == "node.unreachable") | .evidence[] | select(contains("(that time has passed)"))] | length == 1'
  echo "$output" | jq -e '[.findings[] | select(.id == "node.unreachable") | .evidence[] | select(. == "Pods on the node: 4 active, 2 terminating")] | length == 1'
  echo "$output" | jq -e '[.findings[] | select(.id == "node.not_ready") | .title] == ["Node worker-2 is NotReady: the container network (CNI) is not ready"]'
  echo "$output" | jq -e '[.findings[] | select(.id == "node.not_ready") | .evidence[] | select(contains("kindnet-g5h6j (CrashLoopBackOff)"))] | length == 1'
  echo "$output" | jq -e '[.findings[] | select(.id == "node.not_ready") | .evidence[] | select(contains("the kubelet is running and posting status"))] | length == 1'
  echo "$output" | jq -e '[.findings[] | select(.id == "node.ready_flapping") | .object] == ["node/worker-3"]'
  assert_golden "$output" "$SKILL" not-ready.json
}

@test "NotReady Markdown report" {
  pressure not-ready
  [ "$status" -eq 1 ]
  [[ "$output" == *"## Node pressure"* ]]
  [[ "$output" == *"**3 problem(s) found.**"* ]]
  assert_golden "$output" "$SKILL" not-ready.md
}

@test "NODE arguments limit the analysis in replay, and unknown nodes are noted" {
  pressure not-ready worker-2 worker-9 --json
  [ "$status" -eq 1 ]
  echo "$output" | jq -e '[.findings[].id] == ["node.not_ready"]'
  echo "$output" | jq -e '.scope == "nodes worker-2, worker-9"'
  echo "$output" | jq -e '[.notes[] | select(. == "Not found: worker-9.")] | length == 1'
}

@test "DiskPressure with failed image GC and ephemeral-storage evictions" {
  pressure disk-pressure --json
  [ "$status" -eq 1 ]
  assert_finding "$output" node.disk_pressure high
  assert_finding "$output" node.image_gc_failed medium
  assert_finding "$output" node.evicted_ephemeral_storage high
  assert_finding "$output" node.evicted_storage_limit medium
  refute_finding "$output" node.recent_pressure
  echo "$output" | jq -e '[.findings[] | select(.id == "node.evicted_ephemeral_storage") | .title] == ["3 pod(s) were evicted from node worker-1 because it ran low on disk (ephemeral storage)"]'
  echo "$output" | jq -e '[.findings[] | select(.id == "node.evicted_ephemeral_storage") | .evidence[] | select(contains("container shipper used 6Gi, no request"))] | length == 1'
  echo "$output" | jq -e '[.findings[] | select(.id == "node.evicted_ephemeral_storage") | .evidence[] | select(contains("pod object already deleted"))] | length == 1'
  echo "$output" | jq -e '[.findings[] | select(.id == "node.evicted_storage_limit") | .evidence[] | select(contains("EmptyDir volume \"scratch\""))] | length == 1'
  echo "$output" | jq -e '[.findings[] | select(.id == "node.image_gc_failed") | .next_steps[] | select(startswith("Image garbage collection freed nothing"))] | length == 1'
  echo "$output" | jq -e '[.findings[] | select(.id == "node.disk_pressure") | .evidence[] | select(startswith("Event EvictionThresholdMet x4"))] | length == 1'
  echo "$output" | jq -e '[.findings[] | select(.object == "node/worker-2")] | length == 0'
  assert_golden "$output" "$SKILL" disk-pressure.json
}

@test "DiskPressure Markdown report" {
  pressure disk-pressure
  [ "$status" -eq 1 ]
  assert_golden "$output" "$SKILL" disk-pressure.md
}

@test "MemoryPressure with SystemOOM, memory evictions and overcommit; a recovered node close to its limits" {
  pressure memory-pressure --json
  [ "$status" -eq 1 ]
  assert_finding "$output" node.memory_pressure high
  assert_finding "$output" node.evicted_memory high
  assert_finding "$output" node.system_oom medium
  assert_finding "$output" node.memory_overcommit medium
  assert_finding "$output" node.recent_pressure medium
  assert_finding "$output" node.memory_usage_high medium
  assert_finding "$output" node.cpu_usage_high medium
  echo "$output" | jq -e '[.findings[] | select(.id == "node.memory_pressure" or .id == "node.evicted_memory") | .route_to] == ["k8s-oom-forensics", "k8s-oom-forensics"]'
  echo "$output" | jq -e '[.findings[] | select(.id == "node.evicted_memory") | .evidence[] | select(contains("container report used 3Gi, request 512Mi"))] | length == 1'
  echo "$output" | jq -e '[.findings[] | select(.id == "node.memory_overcommit") | .title] == ["Memory limits on node worker-1 add up to 160% of allocatable memory"]'
  echo "$output" | jq -e '[.findings[] | select(.id == "node.system_oom") | .evidence[] | select(contains("victim process: java"))] | length == 1'
  echo "$output" | jq -e '[.findings[] | select(.id == "node.memory_usage_high" or .id == "node.recent_pressure" or .id == "node.cpu_usage_high") | .object] | unique == ["node/worker-2"]'
  assert_golden "$output" "$SKILL" memory-pressure.json
}

@test "PIDPressure evictions and admission rejections; NetworkUnavailable; no metrics or version" {
  pressure pid-pressure --json
  [ "$status" -eq 1 ]
  assert_finding "$output" node.pid_pressure high
  assert_finding "$output" node.evicted_pids high
  assert_finding "$output" node.network_unavailable high
  echo "$output" | jq -e '[.findings[] | select(.id == "node.evicted_pids") | .evidence[] | select(contains("rejected at admission because the node had condition [PIDPressure]"))] | length == 1'
  echo "$output" | jq -e '[.findings[] | select(.id == "node.evicted_pids") | .evidence[] | select(. == "Eviction threshold: 3277 PIDs must stay free; 2891 were free")] | length == 1'
  echo "$output" | jq -e '[.notes[] | select(contains("Node metrics (metrics.k8s.io) were not available"))] | length == 1'
  echo "$output" | jq -e '[.notes[] | select(contains("version skew was not checked"))] | length == 1'
  echo "$output" | jq -e '[.gaps[] | select(startswith("node_metrics:"))] | length == 1'
  assert_golden "$output" "$SKILL" pid-pressure.json
}

@test "cordoned node, leftover out-of-service and stale taints, reboot and stale heartbeat" {
  pressure cordoned --json
  [ "$status" -eq 1 ]
  assert_finding "$output" node.cordoned medium
  assert_finding "$output" node.out_of_service high
  assert_finding "$output" node.rebooted medium
  assert_finding "$output" node.stale_condition_taint low
  assert_finding "$output" node.heartbeat_stale low
  echo "$output" | jq -e '[.findings[] | select(.id == "node.cordoned") | .object] == ["node/worker-1"]'
  echo "$output" | jq -e '[.findings[] | select(.id == "node.cordoned") | .next_steps[] | select(startswith("Proposed (HUMAN-RUN): kubectl uncordon worker-1") and contains("Blast radius:") and contains("Rollback:"))] | length == 1'
  echo "$output" | jq -e '[.findings[] | select(.id == "node.out_of_service") | .next_steps[] | select(contains("kubectl taint nodes worker-3 node.kubernetes.io/out-of-service:NoExecute-"))] | length == 1'
  echo "$output" | jq -e '[.findings[] | select(.id == "node.stale_condition_taint") | .title] == ["Node worker-2 has taint node.kubernetes.io/disk-pressure:NoSchedule, but DiskPressure=False"]'
  echo "$output" | jq -e '[.notes[] | select(contains("3 Ready, 0 NotReady or Unknown, 1 cordoned"))] | length == 1'
  assert_golden "$output" "$SKILL" cordoned.json
}

@test "a cordon on a node that has problems is informational" {
  dir=$(copy_fixture memory-pressure)
  edit "$dir" nodes '.items[0].spec.unschedulable = true'
  run_skill "$SKILL" node-pressure.sh --from-dir "$dir" --json
  [ "$status" -eq 1 ]
  assert_finding "$output" node.cordoned info
  assert_finding "$output" node.memory_pressure high
}

@test "kubelet newer than and too far behind the API server; kube-proxy skew from pod images" {
  pressure version-skew --json
  [ "$status" -eq 1 ]
  assert_finding "$output" node.kubelet_version_skew high
  assert_finding "$output" node.kube_proxy_version_skew medium
  assert_finding "$output" node.other_warning_events info
  echo "$output" | jq -e '[.findings[] | select(.id == "node.kubelet_version_skew") | .object] | sort == ["node/worker-1", "node/worker-2"]'
  echo "$output" | jq -e '[.findings[] | select(.id == "node.kubelet_version_skew") | .title | select(contains("v1.38.1 is newer than the API server (v1.37.0)"))] | length == 1'
  echo "$output" | jq -e '[.findings[] | select(.id == "node.kubelet_version_skew") | .title | select(contains("v1.33.5 is 4 minor versions older"))] | length == 1'
  echo "$output" | jq -e '[.findings[] | select(.id == "node.kube_proxy_version_skew") | .title | select(contains("kube-proxy v1.38.0") and contains("newer than the API server"))] | length == 1'
  echo "$output" | jq -e '[.findings[] | select(.object == "node/worker-3" and .id == "node.kubelet_version_skew")] | length == 0'
  echo "$output" | jq -e '[.notes[] | select(startswith("Kubelet v1.35.2 on worker-3 is 2 minor version(s) older") and contains("supported"))] | length == 1'
  assert_golden "$output" "$SKILL" version-skew.json
}

@test "kubelets older than v1.25 may only be two minor versions behind" {
  dir=$(copy_fixture healthy)
  edit "$dir" version '.serverVersion.gitVersion = "v1.27.3" | .serverVersion.minor = "27" | .serverVersion.emulationMinor = "27"'
  edit "$dir" nodes '.items[0].status.nodeInfo.kubeletVersion = "v1.27.3" | .items[1].status.nodeInfo.kubeletVersion = "v1.24.17" | .items[2].status.nodeInfo.kubeletVersion = "v1.25.16"'
  run_skill "$SKILL" node-pressure.sh --from-dir "$dir" --json
  [ "$status" -eq 1 ]
  echo "$output" | jq -e '[.findings[] | select(.id == "node.kubelet_version_skew") | .title] == ["Kubelet v1.24.17 is 3 minor versions older than the API server (v1.27.3); at most 2 are supported"]'
  echo "$output" | jq -e '[.notes[] | select(startswith("Kubelet v1.25.16 on worker-2 is 2 minor version(s) older"))] | length == 1'
  assert_finding "$output" node.kube_proxy_version_skew medium
}

@test "no pods captured: resource checks are skipped and the gap is explained" {
  dir=$(copy_fixture memory-pressure)
  rm "$dir/node_pods.json"
  run_skill "$SKILL" node-pressure.sh --from-dir "$dir" --json
  [ "$status" -eq 1 ]
  assert_finding "$output" node.memory_pressure high
  refute_finding "$output" node.memory_overcommit
  echo "$output" | jq -e '[.findings[] | select(.id == "node.evicted_memory") | .evidence[] | select(endswith("ago (from its event)"))] | length == 2'
  echo "$output" | jq -e '[.notes[] | select(startswith("Pods on the nodes were not read"))] | length == 1'
}

@test "large clusters: at most 50 nodes analyzed and 20 nodes' pods read, problem nodes first" {
  dir=$(copy_fixture healthy)
  edit "$dir" nodes '.items[1] as $w | .items = [range(0; 55) | . as $i | $w
    | .metadata.name = "node-\(if $i < 10 then "0" else "" end)\($i)"
    | if $i == 54 then .status.conditions |= map(if .type == "Ready" then .status = "False" | .reason = "KubeletNotReady" | .message = "PLEG is not healthy: pleg was last seen active 3m10s ago; threshold is 3m0s" else . end) else . end]'
  run_skill "$SKILL" node-pressure.sh --from-dir "$dir" --json
  [ "$status" -eq 1 ]
  echo "$output" | jq -e '[.findings[] | select(.id == "node.not_ready") | .object] == ["node/node-54"]'
  echo "$output" | jq -e '[.findings[] | select(.id == "node.not_ready") | .title] == ["Node node-54 is NotReady: PLEG is not healthy (the container runtime is not responding)"]'
  echo "$output" | jq -e '.notes[0] == "Analyzed 50 node(s) of 55 (problem nodes first, at most 50): 49 Ready, 1 NotReady or Unknown, 0 cordoned."'
  echo "$output" | jq -e '[.notes[] | select(startswith("Pods were read for 20 of 50 node(s)"))] | length == 1'
  echo "$output" | jq -e '[.notes[] | select(startswith("node/node-54: NotReady"))] | length == 1'
}

@test "usage errors exit 2 and --help exits 0" {
  run_skill "$SKILL" node-pressure.sh -n shop --from-dir "$(fixture "$SKILL" healthy)"
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"cluster-scoped"* ]]
  run_skill "$SKILL" node-pressure.sh --bogus --from-dir "$(fixture "$SKILL" healthy)"
  [ "$status" -eq 2 ]
  run_skill "$SKILL" node-pressure.sh Bad_Node --from-dir "$(fixture "$SKILL" healthy)"
  [ "$status" -eq 2 ]
  run_skill "$SKILL" node-pressure.sh --from-dir "$BATS_TEST_TMPDIR/missing"
  [ "$status" -eq 2 ]
  run_skill "$SKILL" node-pressure.sh --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage: node-pressure.sh"* ]]
}
