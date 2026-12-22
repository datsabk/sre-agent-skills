# Scheduler and admission messages

## FailedScheduling message format

kube-scheduler writes the same text to the `FailedScheduling` event and to the pod's
`PodScheduled` condition (`reason: Unschedulable`):

```text
0/<N> nodes are available: <count> <reason>, <count> <reason>. preemption: 0/<N> nodes are available: ...
```

- Reasons are sorted alphabetically and each node counts once per failing check; the first failing filter wins per node.
- When a PreFilter plugin rejects the pod, the reason has no count and applies to every node, for example `pod has unbound immediate PersistentVolumeClaims` or `persistentvolumeclaim "data" not found`.
- The `preemption:` tail says whether evicting lower-priority pods would help (`Preemption is not helpful for scheduling`, `No preemption victims found for incoming pod`). It is not a list of scheduling reasons.

| Reason text | Plugin | Typical cause |
|---|---|---|
| `Insufficient cpu`, `Insufficient memory`, `Insufficient <resource>`, `Too many pods` | NodeResourcesFit | Requests exceed allocatable minus the requests already placed |
| `node(s) had untolerated taint(s)` (1.35+), `node(s) had untolerated taint {key: value}` (older), `node(s) had taint {...}, that the pod didn't tolerate` (oldest) | TaintToleration | Dedicated or control-plane nodes, or `node.kubernetes.io/*` condition taints |
| `node(s) didn't match Pod's node affinity/selector` | NodeAffinity | nodeSelector or required affinity names labels no node has |
| `node(s) were unschedulable` | NodeUnschedulable | Cordoned nodes |
| `node(s) didn't have free ports for the requested pod ports` | NodePorts | hostPort already used |
| `node(s) didn't match pod topology spread constraints` (`(missing required label)`) | PodTopologySpread | Skew too high, or nodes without the topology key |
| `node(s) didn't match pod affinity rules`, `... pod anti-affinity rules`, `didn't satisfy existing pods anti-affinity rules` | InterPodAffinity | Required (anti-)affinity |
| `node(s) didn't find available persistent volumes to bind`, `node(s) didn't match PersistentVolume's node affinity` (older: `volume node affinity conflict`), `node(s) did not have enough free storage` | VolumeBinding | No matching PV, zonal or local PV elsewhere, storage capacity |

## PersistentVolumeClaims

- A claim whose StorageClass uses `WaitForFirstConsumer` stays Pending until a pod using it is scheduled; that is normal.
- A claim naming a StorageClass that does not exist is treated as immediate binding and never binds; the persistentvolume-controller emits `ProvisioningFailed: storageclass.storage.k8s.io "<name>" not found`.
- `storageClassName: ""` means static binding only: a matching PersistentVolume must exist.

## Pods that are never created

Admission rejects the pod before it exists, so there is nothing Pending. The ReplicaSet (or
StatefulSet) controller records it:

| Message (event `FailedCreate`, `Error creating: pods "<name>" is forbidden: ...`) | Source |
|---|---|
| `exceeded quota: <quota>, requested: pods=1, used: pods=1, limited: pods=1` | ResourceQuota is used up |
| `failed quota: <quota>: must specify limits.cpu for: app; ...` | The quota requires requests/limits the template lacks |
| `status unknown for quota: <quota>, resources: ...` | The quota controller has not computed usage yet (transient) |
| `maximum cpu usage per Container is 500m, but limit is 1`, `minimum memory usage per Container is ...`, `... max limit to request ratio ...` | LimitRange |

The ReplicaSet's `ReplicaFailure` condition keeps the first error until creation succeeds,
so read the latest event for the current cause.

## Scheduling gates

Pods created with `spec.schedulingGates` get `PodScheduled=False`, `reason: SchedulingGated`
("Scheduling is blocked due to non-empty scheduling gates"). The scheduler ignores them until
every gate is removed by the controller that added it.
