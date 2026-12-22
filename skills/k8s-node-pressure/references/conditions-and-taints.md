# Node conditions, heartbeats and taints

## Conditions

| Condition | Set by | Healthy | Meaning when not healthy |
|---|---|---|---|
| `Ready` | kubelet; the node lifecycle controller sets `Unknown` | `True` | `False`: the kubelet runs and reports a problem (runtime, network, storage, shutdown). `Unknown`: no status from the kubelet for longer than `node-monitor-grace-period`. |
| `MemoryPressure` | kubelet eviction manager | `False` | `memory.available` crossed an eviction threshold. |
| `DiskPressure` | kubelet eviction manager | `False` | `nodefs` or `imagefs` space or inodes crossed a threshold. |
| `PIDPressure` | kubelet eviction manager | `False` | `pid.available` crossed a threshold (only if one is configured). |
| `NetworkUnavailable` | cloud route controller or the CNI plugin | `False` or absent | Pod networking on the node is not configured. |
| Others (`KernelDeadlock`, `ReadonlyFilesystem`, `FrequentKubeletRestart`, ...) | node-problem-detector or a provider agent | `False` | A host problem the kubelet does not detect itself. |

Pressure conditions stay `True` for `evictionPressureTransitionPeriod` (default 5m) after usage
drops back, so a node can report pressure for a few minutes after the cause is gone.

## Heartbeats and Leases

- The kubelet computes node status every `nodeStatusUpdateFrequency` (default 10s) and posts it
  when something changed, or at least every `nodeStatusReportFrequency` (default 5m). On a healthy,
  unchanging node, `lastHeartbeatTime` can therefore be up to about 5 minutes old.
- Independently, the kubelet renews its Lease in the `kube-node-lease` namespace about every 10s
  (`nodeLeaseDurationSeconds` default 40s). The Lease is the cheap liveness signal.
- The node lifecycle controller in kube-controller-manager marks the node `Unknown` when neither the
  status nor the Lease was updated within `node-monitor-grace-period` (default 50s; 40s in older
  releases). All of the kubelet's conditions then become `Unknown` with reason `NodeStatusUnknown`
  and message `Kubelet stopped posting node status.` A node whose kubelet never posted status shows
  `NodeStatusNeverUpdated` / `Kubelet never posted node status.`
- The `NodeNotReady` event ("Node X status is now: NodeNotReady") comes from the kubelet when it
  reports `Ready=False`, and from the node controller when it sees `Ready` leave `True`.

Reading the heartbeat in a report:

| Ready | Heartbeat | Interpretation |
|---|---|---|
| `Unknown` | stale (minutes) | The kubelet is not reaching the API server: machine down, kubelet/runtime crashed, or a network partition. |
| `False` | fresh (seconds) | The kubelet is alive and tells you what is wrong in the message. |
| `True` | older than ~10m | The status loop is stuck while the Lease keeps the node Ready, or the capture/clock is off. Check the Lease `renewTime`. |

## Common `Ready=False` messages

| Message contains | Cause | First check |
|---|---|---|
| `container runtime network not ready ... cni plugin not initialized` | The CNI plugin is not running or not configured on the node | The CNI DaemonSet pod on the node (`kubectl get pods -n kube-system -o wide --field-selector spec.nodeName=<node>`) and its logs |
| `PLEG is not healthy: pleg was last seen active ...` | The container runtime does not answer the kubelet in time | Runtime health, node CPU and disk I/O, very many containers |
| `container runtime is down` / `container runtime status check may not have completed yet` | containerd or CRI-O is down or restarting | `systemctl status containerd` on the node |
| `node is shutting down` | Graceful node shutdown in progress | Planned maintenance, spot/preemptible reclaim |
| `missing node capacity for resources` | The kubelet cannot read capacity (cAdvisor, cgroups) | Kubelet logs right after start |

## Taints that follow conditions

The node lifecycle controller keeps these taints in step with the conditions:

| Condition | Taint |
|---|---|
| `Ready=False` | `node.kubernetes.io/not-ready:NoSchedule` and `:NoExecute` |
| `Ready=Unknown` | `node.kubernetes.io/unreachable:NoSchedule` and `:NoExecute` |
| `MemoryPressure=True` | `node.kubernetes.io/memory-pressure:NoSchedule` |
| `DiskPressure=True` | `node.kubernetes.io/disk-pressure:NoSchedule` |
| `PIDPressure=True` | `node.kubernetes.io/pid-pressure:NoSchedule` |
| `NetworkUnavailable=True` | `node.kubernetes.io/network-unavailable:NoSchedule` |
| `spec.unschedulable: true` (cordon) | `node.kubernetes.io/unschedulable:NoSchedule` |

- **Taint-based eviction.** The `DefaultTolerationSeconds` admission plugin gives every pod a
  toleration for `not-ready:NoExecute` and `unreachable:NoExecute` with `tolerationSeconds: 300`,
  so pods are evicted 5 minutes after the NoExecute taint's `timeAdded`. DaemonSet pods tolerate
  these taints without a time limit and stay.
- **Pods on an unreachable node** cannot confirm their termination, so they stay `Terminating`.
  Deployments start replacements elsewhere; StatefulSet pods are not recreated until the old pod is
  gone, which protects against two copies running at once.
- A condition taint that stays after its condition cleared means the node lifecycle controller is
  not reconciling (check kube-controller-manager) or someone added the taint by hand.
- `node-role.kubernetes.io/control-plane:NoSchedule` on control-plane nodes is expected and is
  not a problem.

## Out-of-service (non-graceful node shutdown)

When a node is confirmed shut down and will not come back soon, the `out-of-service` taint lets
the control plane force-delete its pods and detach their volumes, so StatefulSet pods can start
elsewhere. Only add it when the machine is really off; if the node is still running, its pods
could run twice.

```bash
# HUMAN-RUN: mark a node that is confirmed powered off as out of service
kubectl taint nodes <node> node.kubernetes.io/out-of-service=nodeshutdown:NoExecute
```

Blast radius: every pod on the node without a matching toleration is force-deleted and its volumes are detached; StatefulSet pods are recreated on other nodes.
Rollback: `kubectl taint nodes <node> node.kubernetes.io/out-of-service:NoExecute-` (remove it as soon as the node is repaired; the script reports a Ready node that still has it as `node.out_of_service`).
