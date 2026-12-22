## Pending pod scheduling

Context: `kind-sre-agent-skills` · Scope: namespace shop · Generated: 2026-01-01T12:00:00Z · Replay of a saved capture

**2 problem(s) found.**

| # | Severity | Object | Finding |
|---|---|---|---|
| 1 | high | pod/shop/checkout-6d9f8c7b5-k2m4n | No node has enough free cpu for the pod's requests |
| 2 | medium | pod/shop/checkout-6d9f8c7b5-k2m4n | The cluster autoscaler will not add a node for this pod |

### 1. No node has enough free cpu for the pod's requests

- **Severity:** high
- **Object:** `pod/shop/checkout-6d9f8c7b5-k2m4n`
- **Finding id:** `pending.insufficient_resources`

Evidence:

- Scheduler: 0/3 nodes are available: 1 node(s) had untolerated taint {node-role.kubernetes.io/control-plane: }, 2 Insufficient cpu. preemption: 0/3 nodes are available: 1 Preemption is not helpful for scheduling, 2 No preemption victims found for incoming pod.
- 2 node(s): Insufficient cpu
- Pod requests 6 CPU / 512Mi
- Priority: 0 (no PriorityClass), preemptionPolicy: PreemptLowerPriority; preemption: 0/3 nodes are available: 1 Preemption is not helpful for scheduling, 2 No preemption victims found for incoming pod.
- The request exceeds the allocatable resources of every node (largest: 4 CPU / 16Gi): no node can ever fit it
- Computed for control-plane: taint: node-role.kubernetes.io/control-plane:NoSchedule
- Computed for worker-1: resources: Insufficient cpu (free 3, needs 6)
- Computed for worker-2: resources: Insufficient cpu (free 1.5, needs 6)

Next steps (read-only unless marked HUMAN-RUN):

- Lower the request if the workload does not need it, or add nodes with enough allocatable capacity.
- If a cluster autoscaler runs, check its events on the pod (NotTriggerScaleUp / TriggeredScaleUp): kubectl get events -n shop --field-selector involvedObject.name=checkout-6d9f8c7b5-k2m4n
- See what holds the capacity: kubectl describe node <node> (Allocated resources)
- Proposed (HUMAN-RUN), only if the workload really needs less: kubectl set resources deployment/checkout -n shop -c app --requests=cpu=<smaller>,memory=<smaller> (better: change the manifest in source control). Blast radius: a rolling restart of every replica. Rollback: kubectl rollout undo deployment/checkout -n shop

### 2. The cluster autoscaler will not add a node for this pod

- **Severity:** medium
- **Object:** `pod/shop/checkout-6d9f8c7b5-k2m4n`
- **Finding id:** `pending.autoscaler_no_scale_up`

Evidence:

- Event (x5): pod didn't trigger scale-up: 1 max node group size reached, 1 node(s) had untolerated taint {node-role.kubernetes.io/control-plane: }

Next steps (read-only unless marked HUMAN-RUN):

- The message names each node group's reason (max size reached, the pod would not fit a new node, selector or taint mismatch); fix the pod's requests or constraints, or the node group limits.

### Notes

- Checked 1 Pending pod(s) against 3 node(s); 1 object(s) need attention.
