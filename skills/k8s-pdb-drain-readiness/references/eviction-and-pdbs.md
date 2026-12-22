# Evictions, PodDisruptionBudgets and kubectl drain

## What `kubectl drain` does

1. Cordons the node (`spec.unschedulable: true`), even if a later step fails. Rollback is always `kubectl uncordon`.
2. Lists the pods on the node and applies its filters, stopping before any eviction if one fails:

| Pod | Without flag | With flag |
|---|---|---|
| DaemonSet-managed | error | `--ignore-daemonsets`: left running |
| Static (mirror) pod | skipped | skipped |
| Has an `emptyDir` volume | error "Pods with local storage" | `--delete-emptydir-data`: evicted, data deleted |
| No controller owner reference | error "Pods that declare no controller" | `--force`: deleted, never recreated |
| Succeeded or Failed | deleted | deleted |

3. Evicts the remaining pods in parallel through the Eviction API. HTTP 429 (budget exhausted) is retried every 5 seconds until `--timeout` (default: forever). Any other error stops the drain.
4. Waits for every evicted pod to be deleted, up to each pod's `terminationGracePeriodSeconds`.

## How the Eviction API applies a PodDisruptionBudget

- Pods in phase Pending, Succeeded or Failed, and pods already terminating, ignore PDBs.
- More than one PDB selecting the pod: error "This pod has more than one PodDisruptionBudget, which the eviction subresource does not support."
- policy/v1 selectors: an empty selector (`{}`) selects every pod in the namespace; a missing selector selects none.
- A Ready pod needs `status.disruptionsAllowed > 0`, which the eviction decrements. Otherwise: 429 "Cannot evict pod as it would violate the pod's disruption budget" with "The disruption budget X needs N healthy pods and has M currently".
- A not-Ready (running) pod:
  - `unhealthyPodEvictionPolicy: AlwaysAllow`: always evictable.
  - `IfHealthyBudget` (the default): evictable when `currentHealthy >= desiredHealthy` (and `desiredHealthy > 0`), otherwise it needs a disruption like a Ready pod. A workload that is already broken can therefore block node maintenance.

`disruptionsAllowed` is `currentHealthy - desiredHealthy` (never below 0), where `desiredHealthy`
comes from `minAvailable` or `expectedPods - maxUnavailable`.

## Budgets that can never allow a disruption

| Spec | Replicas | disruptionsAllowed |
|---|---|---|
| `minAvailable: 1` | 1 | 0 forever |
| `maxUnavailable: 0` | any | 0 forever |
| `minAvailable: 100%` | any | 0 forever |
| `minAvailable: 2` | 2 | 0 forever |

These need a configuration change (more replicas, or a looser budget). Waiting does not help.

## Why a drain stalls even when the budget allows evictions

With `minAvailable: 1` and two replicas on the same node, the drain evicts one pod, then waits
until its replacement is Ready elsewhere before the budget allows the second eviction. If the
replacement cannot be scheduled (pinned to this node by `nodeSelector` or node affinity, a local
PersistentVolume, or no free capacity), the drain retries forever. Spread replicas with
`topologySpreadConstraints` or pod anti-affinity on `kubernetes.io/hostname` to avoid this.

## Good practice for drainable workloads

- At least two replicas, spread across nodes, with a PDB of `maxUnavailable: 1` (not `minAvailable` equal to the replica count).
- `unhealthyPodEvictionPolicy: AlwaysAllow` unless the application needs its unhealthy pods kept.
- One PDB per set of pods; check selectors for overlap (for example a broad `tier: frontend` budget).
- Data that must survive in a PersistentVolume that other nodes can mount, not `emptyDir` or a local volume.
- A `terminationGracePeriodSeconds` that matches the real shutdown time.
