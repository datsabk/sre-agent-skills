## Pending pod scheduling

Context: `kind-sre-agent-skills` · Scope: namespace shop · Generated: 2026-01-01T12:00:00Z · Replay of a saved capture

**3 problem(s) found.**

| # | Severity | Object | Finding |
|---|---|---|---|
| 1 | high | pod/shop/orders-db-0 | Claim data-orders-db-0 asks for StorageClass "fast-ssd", which does not exist, so it is never provisioned |
| 2 | high | pod/shop/reports-6b7c8d9e0-z9x8c | The pod references PersistentVolumeClaim reports-data, which does not exist |
| 3 | high | pod/shop/search-0 | Claim index-search-0 cannot be bound or provisioned (StorageClass standard, provisioner rancher.io/local-path) |

### 1. Claim data-orders-db-0 asks for StorageClass "fast-ssd", which does not exist, so it is never provisioned

- **Severity:** high
- **Object:** `pod/shop/orders-db-0`
- **Finding id:** `pending.storageclass_missing`

Evidence:

- Scheduler: 0/3 nodes are available: pod has unbound immediate PersistentVolumeClaims. preemption: 0/3 nodes are available: 3 Preemption is not helpful for scheduling.
- Claim shop/data-orders-db-0: Pending, storageClassName=fast-ssd
- StorageClasses in the cluster: standard
- Claim event: ProvisioningFailed: storageclass.storage.k8s.io "fast-ssd" not found

Next steps (read-only unless marked HUMAN-RUN):

- Point storageClassName at an existing class (claims are immutable: recreate the claim), or have the cluster owner create the class.

### 2. The pod references PersistentVolumeClaim reports-data, which does not exist

- **Severity:** high
- **Object:** `pod/shop/reports-6b7c8d9e0-z9x8c`
- **Finding id:** `pending.pvc_not_found`

Evidence:

- Scheduler: 0/3 nodes are available: persistentvolumeclaim "reports-data" not found. preemption: 0/3 nodes are available: 3 Preemption is not helpful for scheduling.
- Claim shop/reports-data: not found

Next steps (read-only unless marked HUMAN-RUN):

- Create the claim or fix claimName in the pod template (a StatefulSet creates its claims from volumeClaimTemplates).

### 3. Claim index-search-0 cannot be bound or provisioned (StorageClass standard, provisioner rancher.io/local-path)

- **Severity:** high
- **Object:** `pod/shop/search-0`
- **Finding id:** `pending.pvc_unbound`

Evidence:

- Scheduler: 0/3 nodes are available: 1 node(s) had untolerated taint(s), 2 node(s) didn't find available persistent volumes to bind. preemption: 0/3 nodes are available: 3 Preemption is not helpful for scheduling.
- Claim shop/index-search-0: Pending, volumeBindingMode=WaitForFirstConsumer
- 2 node(s): node(s) didn't find available persistent volumes to bind
- Claim event: ProvisioningFailed: failed to provision volume with StorageClass "standard": configuration error, no node was specified

Next steps (read-only unless marked HUMAN-RUN):

- Check the provisioner for this class (its controller logs) and the claim: kubectl describe pvc index-search-0 -n shop

### Notes

- Checked 3 Pending pod(s) against 3 node(s); 3 object(s) need attention.
