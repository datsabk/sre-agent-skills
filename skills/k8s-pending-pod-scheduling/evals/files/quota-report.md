## Pending pod scheduling

Context: `kind-sre-agent-skills` · Scope: namespace shop · Generated: 2026-01-01T12:00:00Z · Replay of a saved capture

**2 problem(s) found.**

| # | Severity | Object | Finding |
|---|---|---|---|
| 1 | high | deployment/shop/web | Pods cannot be created: ResourceQuota pod-count is used up |
| 2 | high | deployment/shop/worker | Pods cannot be created: a LimitRange rejects the pod's requests or limits |

### 1. Pods cannot be created: ResourceQuota pod-count is used up

- **Severity:** high
- **Object:** `deployment/shop/web`
- **Finding id:** `pending.quota_exceeded`

Evidence:

- ReplicaSet web-5d7f8b9c6: 1 of 3 pod(s) exist
- FailedCreate event (x12): Error creating: pods "web-5d7f8b9c6-x7k2p" is forbidden: exceeded quota: pod-count, requested: pods=1, used: pods=1, limited: pods=1
- Requested pods=1, used pods=1, limit pods=1
- ResourceQuota pod-count: pods 1/1

Next steps (read-only unless marked HUMAN-RUN):

- Free quota (scale down or delete unused workloads) or ask the namespace owner to raise the quota; the controller retries on its own once there is room.
- Proposed (HUMAN-RUN), by the namespace owner: raise spec.hard of ResourceQuota pod-count in source control (or kubectl edit resourcequota pod-count -n <namespace>). Blast radius: the namespace can consume more cluster capacity. Rollback: restore the previous spec.hard values.
- Check: kubectl describe replicaset web-5d7f8b9c6 -n shop

### 2. Pods cannot be created: a LimitRange rejects the pod's requests or limits

- **Severity:** high
- **Object:** `deployment/shop/worker`
- **Finding id:** `pending.limitrange_rejected`

Evidence:

- ReplicaSet worker-6c7d8e9f0: 0 of 2 pod(s) exist
- FailedCreate event (x8): Error creating: pods "worker-6c7d8e9f0-q1w2e" is forbidden: maximum cpu usage per Container is 500m, but limit is 1
- ResourceQuota pod-count: pods 1/1
- LimitRange cpu-limits: Container max={"cpu":"500m"} min={}

Next steps (read-only unless marked HUMAN-RUN):

- Bring the container requests and limits within the LimitRange shown in the evidence, or ask the namespace owner to change it.
- Check: kubectl describe replicaset worker-6c7d8e9f0 -n shop

### Notes

- Checked 0 Pending pod(s) against 3 node(s); 2 object(s) need attention.
