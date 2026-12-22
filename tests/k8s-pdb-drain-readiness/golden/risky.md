## Drain readiness

Context: `kind-sre-agent-skills` · Scope: node worker-1 · Generated: 2026-01-01T12:00:00Z · Replay of a saved capture

**6 problem(s) found.**

| # | Severity | Object | Finding |
|---|---|---|---|
| 1 | medium | node/worker-1 | RISKY: draining worker-1 completes but disrupts workloads or deletes data |
| 2 | medium | pod/shop/debug-shell | Pod has no controller: drain refuses it without --force, and with --force it is deleted for good |
| 3 | medium | pod/shop/orders-db-0 | Pod uses a PersistentVolume that only this node can mount; its replacement stays Pending until the node is back |
| 4 | medium | pod/shop/payments-worker-3a4b5c6d7-i8o9p | Only replica of Deployment payments-worker: the drain causes an outage until its replacement is Ready elsewhere |
| 5 | low | pod/shop/payments-worker-3a4b5c6d7-i8o9p | Pod may take up to 15m to terminate (terminationGracePeriodSeconds=900) |
| 6 | low | pod/shop/thumbnailer-4f5e6d7c8-w2e3r | Pod has emptyDir data that is deleted with it (needs --delete-emptydir-data) |

### 1. RISKY: draining worker-1 completes but disrupts workloads or deletes data

- **Severity:** medium
- **Object:** `node/worker-1`
- **Finding id:** `drain.verdict`

Evidence:

- Node: Ready
- Pods on the node: 5 (4 to evict, 1 DaemonSet pod(s) left in place with --ignore-daemonsets, 0 static pod(s) skipped, 0 already terminating, 0 finished)
- Findings: drain.emptydir_data x1, drain.local_pv x1, drain.long_grace_period x1, drain.single_replica x1, drain.unmanaged_pod x1
- Recreated pods request 950m CPU / 1.7Gi; other Ready, uncordoned nodes: 2 (1 with NoSchedule/NoExecute taints)

Next steps (read-only unless marked HUMAN-RUN):

- Proposed (HUMAN-RUN): kubectl cordon worker-1 && kubectl drain worker-1 --ignore-daemonsets --delete-emptydir-data --force. Blast radius: evicts 4 pod(s) (shop/debug-shell, shop/thumbnailer-4f5e6d7c8-w2e3r, shop/payments-worker-3a4b5c6d7-i8o9p, shop/orders-db-0); deletes 1 unmanaged pod(s) for good (shop/debug-shell); discards the emptyDir data of shop/thumbnailer-4f5e6d7c8-w2e3r; takes 1 single-replica workload(s) offline until rescheduled; no new pods are scheduled on worker-1 until it is uncordoned. Rollback: kubectl uncordon worker-1 (evicted pods do not move back by themselves; pods deleted with --force are gone; emptyDir data cannot be restored).
- To test the evictions against the budgets without evicting anything, a human can run the server-side dry run: kubectl drain worker-1 --ignore-daemonsets --delete-emptydir-data --force --dry-run=server --timeout=60s

### 2. Pod has no controller: drain refuses it without --force, and with --force it is deleted for good

- **Severity:** medium
- **Object:** `pod/shop/debug-shell`
- **Finding id:** `drain.unmanaged_pod`

Evidence:

- ownerReferences: no controller
- Phase: Running

Next steps (read-only unless marked HUMAN-RUN):

- Save its manifest before anything else (read-only): kubectl get pod debug-shell -n shop -o yaml
- Prefer running it under a Deployment or StatefulSet before the drain; nothing recreates a bare pod after it is deleted.

### 3. Pod uses a PersistentVolume that only this node can mount; its replacement stays Pending until the node is back

- **Severity:** medium
- **Object:** `pod/shop/orders-db-0`
- **Finding id:** `drain.local_pv`

Evidence:

- PersistentVolume local-pv-worker-1 (local volume /mnt/disks/ssd1) for claim data-orders-db-0
- Node affinity: kubernetes.io/hostname In [worker-1]

Next steps (read-only unless marked HUMAN-RUN):

- Plan downtime for this replica, or move the data to storage that other nodes can mount; uncordoning the node brings the pod back.
- Check the claim: kubectl get pvc data-orders-db-0 -n shop -o wide

### 4. Only replica of Deployment payments-worker: the drain causes an outage until its replacement is Ready elsewhere

- **Severity:** medium
- **Object:** `pod/shop/payments-worker-3a4b5c6d7-i8o9p`
- **Finding id:** `drain.single_replica`

Evidence:

- Deployment payments-worker: replicas=1
- No PodDisruptionBudget selects it, so the eviction is not delayed

Next steps (read-only unless marked HUMAN-RUN):

- Proposed (HUMAN-RUN): kubectl scale deployment/payments-worker -n shop --replicas=2 before the drain (and add a PodDisruptionBudget). Blast radius: one more pod runs and uses its requests. Rollback: kubectl scale deployment/payments-worker -n shop --replicas=1

### 5. Pod may take up to 15m to terminate (terminationGracePeriodSeconds=900)

- **Severity:** low
- **Object:** `pod/shop/payments-worker-3a4b5c6d7-i8o9p`
- **Finding id:** `drain.long_grace_period`

Evidence:

- terminationGracePeriodSeconds: 900

Next steps (read-only unless marked HUMAN-RUN):

- The drain waits for the pod to exit; allow for it in the maintenance window. Shorten it with --grace-period only if a faster shutdown is safe for this application.

### 6. Pod has emptyDir data that is deleted with it (needs --delete-emptydir-data)

- **Severity:** low
- **Object:** `pod/shop/thumbnailer-4f5e6d7c8-w2e3r`
- **Finding id:** `drain.emptydir_data`

Evidence:

- emptyDir volumes: scratch, cache

Next steps (read-only unless marked HUMAN-RUN):

- Confirm the emptyDir volumes hold only cache or scratch data; anything else is lost when the pod is evicted.

### Notes

- Checked 1 node(s): 0 BLOCKED, 1 RISKY, 0 READY. Each node is evaluated as if it were the only one drained.
- The capacity check is approximate: it uses pod requests, nodeSelector, required node affinity, taints and PersistentVolume node affinity, and ignores pod (anti-)affinity and topology spread.
