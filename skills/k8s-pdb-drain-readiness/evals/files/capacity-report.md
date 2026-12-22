## Drain readiness

Context: `kind-sre-agent-skills` · Scope: node worker-1 · Generated: 2026-01-01T12:00:00Z · Replay of a saved capture

**5 problem(s) found.**

| # | Severity | Object | Finding |
|---|---|---|---|
| 1 | high | node/worker-1 | BLOCKED: draining worker-1 would not complete |
| 2 | high | pdb/shop/reports-pdb | Drain of worker-1 would stall on PodDisruptionBudget reports-pdb: it allows 1 disruption(s), the node runs 2 of its pods, and their replacements cannot start elsewhere |
| 3 | medium | node/worker-1 | Other schedulable nodes lack room for 2 evicted pod(s); they would stay Pending |
| 4 | medium | pod/shop/reports-8e9f0a1b2-m3q4w | No other schedulable node matches this pod's placement rules; its replacement will stay Pending |
| 5 | medium | pod/shop/reports-8e9f0a1b2-v9b0n | No other schedulable node matches this pod's placement rules; its replacement will stay Pending |
| 6 | info | pdb/shop/api-pdb | PodDisruptionBudget api-pdb lets the drain of worker-1 evict 1 of its 2 pods at a time |

### 1. BLOCKED: draining worker-1 would not complete

- **Severity:** high
- **Object:** `node/worker-1`
- **Finding id:** `drain.verdict`

Evidence:

- Node: Ready
- Pods on the node: 7 (6 to evict, 1 DaemonSet pod(s) left in place with --ignore-daemonsets, 0 static pod(s) skipped, 0 already terminating, 0 finished)
- Findings: drain.insufficient_capacity x1, drain.no_eligible_node x2, drain.pdb_stall x1
- Recreated pods request 3.6 CPU / 2.7Gi; other Ready, uncordoned nodes: 2 (1 with NoSchedule/NoExecute taints)

Next steps (read-only unless marked HUMAN-RUN):

- Resolve the high-severity findings for this node first; as things stand the drain hangs or fails.
- Proposed (HUMAN-RUN), only after the blockers are resolved: kubectl cordon worker-1 && kubectl drain worker-1 --ignore-daemonsets. Blast radius: evicts 6 pod(s) (shop/batch-6f7a8b9c0-a1s2d, shop/batch-6f7a8b9c0-f3g4h, shop/api-7c8d9e0f1-j5k6l, shop/api-7c8d9e0f1-z7x8c, shop/reports-8e9f0a1b2-v9b0n, shop/reports-8e9f0a1b2-m3q4w); no new pods are scheduled on worker-1 until it is uncordoned. Rollback: kubectl uncordon worker-1 (evicted pods do not move back by themselves).
- To test the evictions against the budgets without evicting anything, a human can run the server-side dry run: kubectl drain worker-1 --ignore-daemonsets --dry-run=server --timeout=60s

### 2. Drain of worker-1 would stall on PodDisruptionBudget reports-pdb: it allows 1 disruption(s), the node runs 2 of its pods, and their replacements cannot start elsewhere

- **Severity:** high
- **Object:** `pdb/shop/reports-pdb`
- **Finding id:** `drain.pdb_stall`

Evidence:

- PodDisruptionBudget reports-pdb: maxUnavailable=1, disruptionsAllowed=1, currentHealthy=2, desiredHealthy=1, expectedPods=2, unhealthyPodEvictionPolicy=IfHealthyBudget (default)
- Pods on worker-1: shop/reports-8e9f0a1b2-v9b0n, shop/reports-8e9f0a1b2-m3q4w
- Replacements that cannot be scheduled on another node: shop/reports-8e9f0a1b2-v9b0n, shop/reports-8e9f0a1b2-m3q4w

Next steps (read-only unless marked HUMAN-RUN):

- The drain evicts 1 pod(s), then retries the rest until a replacement is Ready, which cannot happen; fix the placement or capacity findings for these pods first (no_eligible_node, local_pv, insufficient_capacity).

### 3. Other schedulable nodes lack room for 2 evicted pod(s); they would stay Pending

- **Severity:** medium
- **Object:** `node/worker-1`
- **Finding id:** `drain.insufficient_capacity`

Evidence:

- Recreated pods request 3.6 CPU / 2.7Gi in total
- Free on other inspected nodes (allocatable minus requests): control-plane 3.7 CPU / 16Gi, 108 pod slot(s) [tainted: node-role.kubernetes.io/control-plane:NoSchedule]; worker-2 1 CPU / 8Gi, 108 pod slot(s)
- Does not fit: shop/batch-6f7a8b9c0-a1s2d requests 1.5 CPU / 1Gi
- Does not fit: shop/batch-6f7a8b9c0-f3g4h requests 1.5 CPU / 1Gi

Next steps (read-only unless marked HUMAN-RUN):

- Add capacity first (scale the node group or add a node) or lower over-sized requests; the scheduler places pods by requests, not by actual usage.
- Compare requests with usage: kubectl top pods -A --sort-by=cpu

### 4. No other schedulable node matches this pod's placement rules; its replacement will stay Pending

- **Severity:** medium
- **Object:** `pod/shop/reports-8e9f0a1b2-m3q4w`
- **Finding id:** `drain.no_eligible_node`

Evidence:

- required node affinity: kubernetes.io/hostname In [worker-1]
- Pod tolerations (besides the default not-ready/unreachable ones): none
- Other schedulable nodes: control-plane (taints: node-role.kubernetes.io/control-plane:NoSchedule), worker-2

Next steps (read-only unless marked HUMAN-RUN):

- Relax the pinning (for example a kubernetes.io/hostname selector) in source control, or plan downtime for this pod.

### 5. No other schedulable node matches this pod's placement rules; its replacement will stay Pending

- **Severity:** medium
- **Object:** `pod/shop/reports-8e9f0a1b2-v9b0n`
- **Finding id:** `drain.no_eligible_node`

Evidence:

- required node affinity: kubernetes.io/hostname In [worker-1]
- Pod tolerations (besides the default not-ready/unreachable ones): none
- Other schedulable nodes: control-plane (taints: node-role.kubernetes.io/control-plane:NoSchedule), worker-2

Next steps (read-only unless marked HUMAN-RUN):

- Relax the pinning (for example a kubernetes.io/hostname selector) in source control, or plan downtime for this pod.

### 6. PodDisruptionBudget api-pdb lets the drain of worker-1 evict 1 of its 2 pods at a time

- **Severity:** info
- **Object:** `pdb/shop/api-pdb`
- **Finding id:** `drain.pdb_wait`

Evidence:

- PodDisruptionBudget api-pdb: minAvailable=1, disruptionsAllowed=1, currentHealthy=2, desiredHealthy=1, expectedPods=2, unhealthyPodEvictionPolicy=IfHealthyBudget (default)
- Pods on worker-1: shop/api-7c8d9e0f1-j5k6l, shop/api-7c8d9e0f1-z7x8c

Next steps (read-only unless marked HUMAN-RUN):

- The drain evicts the rest as soon as the replacements are Ready on other nodes; expect it to take a few minutes.

### Notes

- Checked 1 node(s): 1 BLOCKED, 0 RISKY, 0 READY. Each node is evaluated as if it were the only one drained.
- The capacity check is approximate: it uses pod requests, nodeSelector, required node affinity, taints and PersistentVolume node affinity, and ignores pod (anti-)affinity and topology spread.
