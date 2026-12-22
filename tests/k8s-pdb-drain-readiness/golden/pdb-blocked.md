## Drain readiness

Context: `kind-sre-agent-skills` · Scope: node worker-1 · Generated: 2026-01-01T12:00:00Z · Replay of a saved capture

**4 problem(s) found.**

| # | Severity | Object | Finding |
|---|---|---|---|
| 1 | high | node/worker-1 | BLOCKED: draining worker-1 would not complete |
| 2 | high | pod/batch/nightly-5c4b3a2d1-d2f3g | Eviction is blocked by PodDisruptionBudget batch-all (0 disruptions allowed); the drain would retry it forever |
| 3 | high | pod/shop/cart-6b8d9f7c5-r4t5y | Pod is selected by 2 PodDisruptionBudgets, so the eviction API refuses to evict it |
| 4 | high | pod/shop/checkout-7f9c6d5b8-q8w7e | Eviction is blocked by PodDisruptionBudget checkout-pdb (0 disruptions allowed); the drain would retry it forever |

### 1. BLOCKED: draining worker-1 would not complete

- **Severity:** high
- **Object:** `node/worker-1`
- **Finding id:** `drain.verdict`

Evidence:

- Node: Ready
- Pods on the node: 4 (3 to evict, 1 DaemonSet pod(s) left in place with --ignore-daemonsets, 0 static pod(s) skipped, 0 already terminating, 0 finished)
- Findings: drain.multiple_pdbs x1, drain.pdb_blocks x2
- Recreated pods request 400m CPU / 512Mi; other Ready, uncordoned nodes: 2 (1 with NoSchedule/NoExecute taints)

Next steps (read-only unless marked HUMAN-RUN):

- Resolve the high-severity findings for this node first; as things stand the drain hangs or fails.
- Proposed (HUMAN-RUN), only after the blockers are resolved: kubectl cordon worker-1 && kubectl drain worker-1 --ignore-daemonsets. Blast radius: evicts 3 pod(s) (shop/checkout-7f9c6d5b8-q8w7e, shop/cart-6b8d9f7c5-r4t5y, batch/nightly-5c4b3a2d1-d2f3g); no new pods are scheduled on worker-1 until it is uncordoned. Rollback: kubectl uncordon worker-1 (evicted pods do not move back by themselves).
- To test the evictions against the budgets without evicting anything, a human can run the server-side dry run: kubectl drain worker-1 --ignore-daemonsets --dry-run=server --timeout=60s

### 2. Eviction is blocked by PodDisruptionBudget batch-all (0 disruptions allowed); the drain would retry it forever

- **Severity:** high
- **Object:** `pod/batch/nightly-5c4b3a2d1-d2f3g`
- **Finding id:** `drain.pdb_blocks`

Evidence:

- PodDisruptionBudget batch-all: minAvailable=2, disruptionsAllowed=0, currentHealthy=2, desiredHealthy=2, expectedPods=2, unhealthyPodEvictionPolicy=IfHealthyBudget (default)
- Selector: {} (every pod in the namespace)
- Workload: Deployment nightly with 2 replica(s)
- Pod Ready: true

Next steps (read-only unless marked HUMAN-RUN):

- kubectl get pdb batch-all -n batch -o yaml
- This budget can never allow a disruption: it requires 2 healthy pod(s) and only 2 exist.
- Proposed (HUMAN-RUN): kubectl scale deployment/nightly -n batch --replicas=3 and wait until the new pod is Ready on another node, then drain. Blast radius: one more pod of nightly runs and uses its requests. Rollback: kubectl scale deployment/nightly -n batch --replicas=2

### 3. Pod is selected by 2 PodDisruptionBudgets, so the eviction API refuses to evict it

- **Severity:** high
- **Object:** `pod/shop/cart-6b8d9f7c5-r4t5y`
- **Finding id:** `drain.multiple_pdbs`

Evidence:

- PodDisruptionBudget cart-pdb: maxUnavailable=1, disruptionsAllowed=1, currentHealthy=3, desiredHealthy=2, expectedPods=3, unhealthyPodEvictionPolicy=IfHealthyBudget (default); selector: app=cart
- PodDisruptionBudget frontend-pdb: minAvailable=50%, disruptionsAllowed=1, currentHealthy=3, desiredHealthy=2, expectedPods=3, unhealthyPodEvictionPolicy=IfHealthyBudget (default); selector: tier In [frontend]
- The eviction API answers "This pod has more than one PodDisruptionBudget, which the eviction subresource does not support." and kubectl drain fails for this pod.

Next steps (read-only unless marked HUMAN-RUN):

- Compare the selectors: kubectl get pdb -n shop -o wide
- Proposed (HUMAN-RUN): make the selectors disjoint in source control, or delete the redundant budget: kubectl delete pdb frontend-pdb -n shop. Blast radius: pods selected only by that budget lose disruption protection. Rollback: re-apply the PodDisruptionBudget manifest.

### 4. Eviction is blocked by PodDisruptionBudget checkout-pdb (0 disruptions allowed); the drain would retry it forever

- **Severity:** high
- **Object:** `pod/shop/checkout-7f9c6d5b8-q8w7e`
- **Finding id:** `drain.pdb_blocks`

Evidence:

- PodDisruptionBudget checkout-pdb: minAvailable=1, disruptionsAllowed=0, currentHealthy=1, desiredHealthy=1, expectedPods=1, unhealthyPodEvictionPolicy=IfHealthyBudget (default)
- Selector: app=checkout
- Workload: Deployment checkout with 1 replica(s)
- Pod Ready: true

Next steps (read-only unless marked HUMAN-RUN):

- kubectl get pdb checkout-pdb -n shop -o yaml
- This budget can never allow a disruption: it requires 1 healthy pod(s) and only 1 exist.
- Proposed (HUMAN-RUN): kubectl scale deployment/checkout -n shop --replicas=2 and wait until the new pod is Ready on another node, then drain. Blast radius: one more pod of checkout runs and uses its requests. Rollback: kubectl scale deployment/checkout -n shop --replicas=1

### Notes

- Checked 1 node(s): 1 BLOCKED, 0 RISKY, 0 READY. Each node is evaluated as if it were the only one drained.
- The capacity check is approximate: it uses pod requests, nodeSelector, required node affinity, taints and PersistentVolume node affinity, and ignores pod (anti-)affinity and topology spread.
