## Node pressure

Context: `kind-sre-agent-skills` · Scope: all nodes · Generated: 2026-01-01T12:00:00Z · Replay of a saved capture

**7 problem(s) found.**

| # | Severity | Object | Finding |
|---|---|---|---|
| 1 | high | node/worker-1 | 2 pod(s) were evicted from node worker-1 because it ran low on memory |
| 2 | high | node/worker-1 | Node worker-1 reports MemoryPressure: the kubelet is evicting pods to reclaim memory |
| 3 | medium | node/worker-1 | Memory limits on node worker-1 add up to 160% of allocatable memory |
| 4 | medium | node/worker-1 | Kernel OOM killer fired on node worker-1 2 time(s) |
| 5 | medium | node/worker-2 | CPU usage on node worker-2 is 93% of allocatable |
| 6 | medium | node/worker-2 | Memory usage on node worker-2 is 92% of allocatable |
| 7 | medium | node/worker-2 | Node worker-2 had MemoryPressure recently and has recovered |

### 1. 2 pod(s) were evicted from node worker-1 because it ran low on memory

- **Severity:** high
- **Object:** `node/worker-1`
- **Finding id:** `node.evicted_memory`

Evidence:

- Evictions: 2, latest 6m30s ago
- Eviction threshold: 100Mi must stay available; 85Mi was available
- shop/report-gen-58d7c6b4f9-w2e3r (Deployment report-gen): container report used 3Gi, request 512Mi, 6m30s ago
- shop/batch-import-29475000-zx9cv (Job batch-import-29475000): container importer used 1.1Gi, no request, 9m ago

Next steps (read-only unless marked HUMAN-RUN):

- Under memory pressure the kubelet evicts BestEffort pods first, then the pods whose usage most exceeds their memory request; set requests close to real usage so the scheduler reserves that memory.
- Analyze the evicted workloads (requests vs working set, limits, heap settings) with the k8s-oom-forensics skill in their namespace.
- List evicted pods: kubectl get events -A --field-selector reason=Evicted --sort-by=.lastTimestamp

Related skill: `k8s-oom-forensics`

### 2. Node worker-1 reports MemoryPressure: the kubelet is evicting pods to reclaim memory

- **Severity:** high
- **Object:** `node/worker-1`
- **Finding id:** `node.memory_pressure`

Evidence:

- MemoryPressure=True since 2026-01-01T11:50:00Z (10m ago); reason KubeletHasInsufficientMemory: kubelet has insufficient memory available
- Memory: requests 4.5Gi (60%), limits 12Gi (160%), usage 7Gi (93%) of 7.5Gi allocatable
- Taint node.kubernetes.io/memory-pressure:NoSchedule: new pods without a matching toleration are not scheduled here
- Event EvictionThresholdMet x3, last 6m30s ago: Attempting to reclaim memory
- Event NodeHasInsufficientMemory x1, last 10m ago: Node worker-1 status is now: NodeHasInsufficientMemory
- Pods evicted for memory: 2 (see node.evicted_memory)
- Pods with a container that has no memory limit: kube-system/kube-proxy-r5t6y

Next steps (read-only unless marked HUMAN-RUN):

- The kubelet evicts BestEffort pods first, then the pods whose memory usage most exceeds their request, until memory.available is back above its threshold (default 100Mi).
- Find the largest consumers: kubectl get pods -A -o wide --field-selector spec.nodeName=worker-1, then kubectl top pods -n <namespace> --sort-by=memory.
- If node usage is far above the sum of its pods' usage, memory is used outside pods (system daemons, kernel); compare kubectl top node with kubectl top pods.
- Analyze the affected workloads' requests, limits and heap settings with the k8s-oom-forensics skill.

Related skill: `k8s-oom-forensics`

### 3. Memory limits on node worker-1 add up to 160% of allocatable memory

- **Severity:** medium
- **Object:** `node/worker-1`
- **Finding id:** `node.memory_overcommit`

Evidence:

- Memory: requests 4.5Gi (60%), limits 12Gi (160%), usage 7Gi (93%) of 7.5Gi allocatable
- Pods with a container that has no memory limit (not counted above): kube-system/kube-proxy-r5t6y

Next steps (read-only unless marked HUMAN-RUN):

- Limits above allocatable are allowed, but when several pods use their limits at once the node runs out of memory: pods are evicted or the kernel OOM killer fires.
- The scheduler packs nodes by requests: set requests close to real usage, and spread memory-heavy workloads across nodes.

### 4. Kernel OOM killer fired on node worker-1 2 time(s)

- **Severity:** medium
- **Object:** `node/worker-1`
- **Finding id:** `node.system_oom`

Evidence:

- Event SystemOOM x2, last 10m50s ago: System OOM encountered, victim process: java, pid: 48211

Next steps (read-only unless marked HUMAN-RUN):

- A SystemOOM means the node as a whole ran out of memory (not one container hitting its own limit): look for pods without memory limits and for limits that add up to more than allocatable.
- Per-container OOMKilled restarts are analyzed with the k8s-oom-forensics skill.

### 5. CPU usage on node worker-2 is 93% of allocatable

- **Severity:** medium
- **Object:** `node/worker-2`
- **Finding id:** `node.cpu_usage_high`

Evidence:

- CPU: requests 2.1 (53%), limits 3.1 (79%), usage 3.6 (93%) of 3.9 allocatable

Next steps (read-only unless marked HUMAN-RUN):

- CPU is compressible, so there are no CPU evictions, but a saturated node slows the kubelet and the runtime: probes time out and status updates can be late enough to flip the node NotReady.
- Find the busiest pods: kubectl top pods -A --sort-by=cpu; CPU limits throttle a container, requests only reserve capacity.

### 6. Memory usage on node worker-2 is 92% of allocatable

- **Severity:** medium
- **Object:** `node/worker-2`
- **Finding id:** `node.memory_usage_high`

Evidence:

- Memory: requests 8Gi (55%), limits 11Gi (75%), usage 13.5Gi (92%) of 14.5Gi allocatable

Next steps (read-only unless marked HUMAN-RUN):

- Usage near allocatable leaves little room before the kubelet's eviction threshold (memory.available, default 100Mi of capacity); the next burst causes MemoryPressure and evictions.
- Find the largest consumers: kubectl top pods -A --sort-by=memory; compare their usage with their requests.

### 7. Node worker-2 had MemoryPressure recently and has recovered

- **Severity:** medium
- **Object:** `node/worker-2`
- **Finding id:** `node.recent_pressure`

Evidence:

- MemoryPressure=False since 2026-01-01T11:31:00Z (29m ago); reason KubeletHasSufficientMemory: kubelet has sufficient memory available
- Event EvictionThresholdMet x1, last 35m ago: Attempting to reclaim memory
- Event NodeHasInsufficientMemory x1, last 35m ago: Node worker-2 status is now: NodeHasInsufficientMemory

Next steps (read-only unless marked HUMAN-RUN):

- Pressure that comes and goes usually means the node runs close to its eviction thresholds; compare usage with allocatable and look for bursty workloads.
- Pods evicted during the episode are listed in node.evicted_* findings when their pods or events are still present.

### Notes

- Analyzed 2 node(s): 2 Ready, 0 NotReady or Unknown, 0 cordoned.
- API server v1.37.0. Kubelet versions: v1.37.0 (2 node(s)).
- node/worker-1: Ready, kubelet v1.37.0, 6 pod(s) of 110; CPU requests 1.6 (40%), limits 2.1 (53%), usage 2.4 (61%) of 3.9 allocatable; memory requests 4.5Gi (60%), limits 12Gi (160%), usage 7Gi (93%) of 7.5Gi allocatable
- node/worker-2: Ready, kubelet v1.37.0, 4 pod(s) of 110; CPU requests 2.1 (53%), limits 3.1 (79%), usage 3.6 (93%) of 3.9 allocatable; memory requests 8Gi (55%), limits 11Gi (75%), usage 13.5Gi (92%) of 14.5Gi allocatable
