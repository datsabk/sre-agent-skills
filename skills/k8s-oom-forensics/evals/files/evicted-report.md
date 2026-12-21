## OOM forensics

Context: `kind-sre-agent-skills` · Scope: namespace shop · Generated: 2026-01-01T12:00:00Z · Replay of a saved capture

**3 problem(s) found.**

| # | Severity | Object | Finding |
|---|---|---|---|
| 1 | high | node/kind-worker2 | Node kind-worker2 reports MemoryPressure |
| 2 | high | pod/shop/report-gen-58d7c6b4f9-w2e3r | Pod was evicted because its node ran low on memory (node-pressure eviction, not a container OOM kill) |
| 3 | medium | node/kind-worker2 | Kernel OOM killer fired on node kind-worker2 (2 time(s)) |

### 1. Node kind-worker2 reports MemoryPressure

- **Severity:** high
- **Object:** `node/kind-worker2`
- **Finding id:** `oom.node_memory_pressure`

Evidence:

- MemoryPressure=True since 2026-01-01T11:38:00Z: kubelet has insufficient memory available
- Allocatable memory: 7.6Gi

Next steps (read-only unless marked HUMAN-RUN):

- The kubelet is evicting pods on this node; run the k8s-node-pressure skill to see what consumes memory there.

Related skill: `k8s-node-pressure`

### 2. Pod was evicted because its node ran low on memory (node-pressure eviction, not a container OOM kill)

- **Severity:** high
- **Object:** `pod/shop/report-gen-58d7c6b4f9-w2e3r`
- **Finding id:** `oom.evicted_memory_pressure`

Evidence:

- Message: The node was low on resource: memory. Threshold quantity: 100Mi, available: 92160Ki. Container report was using 1843200Ki, request is 256Mi, has larger consumption of memory.
- Node: kind-worker2
- Container report was using 1.7Gi against a request of 256Mi

Next steps (read-only unless marked HUMAN-RUN):

- The kubelet evicts the pods whose usage most exceeds their memory request first; set the request close to real usage so the scheduler reserves that memory.
- Check the node's memory pressure and what else runs there with the k8s-node-pressure skill.

Related skill: `k8s-node-pressure`

### 3. Kernel OOM killer fired on node kind-worker2 (2 time(s))

- **Severity:** medium
- **Object:** `node/kind-worker2`
- **Finding id:** `oom.system_oom`

Evidence:

- Latest: System OOM encountered, victim process: python3, pid: 41234 at 2026-01-01T11:40:30Z

Next steps (read-only unless marked HUMAN-RUN):

- SystemOOM events mean the node as a whole ran out of memory; check node memory pressure and pods without limits.

Related skill: `k8s-node-pressure`

### Notes

- Analyzed 1 pod(s) on 1 node(s).
- Metrics API data was not available, so working-set comparisons were skipped.
