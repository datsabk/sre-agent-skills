## Node pressure

Context: `kind-sre-agent-skills` · Scope: all nodes · Generated: 2026-01-01T12:00:00Z · Replay of a saved capture

**3 problem(s) found.**

| # | Severity | Object | Finding |
|---|---|---|---|
| 1 | critical | node/worker-1 | Node worker-1 is unreachable: its kubelet has not reported status for 9m (Ready=Unknown) |
| 2 | critical | node/worker-2 | Node worker-2 is NotReady: the container network (CNI) is not ready |
| 3 | medium | node/worker-3 | Node worker-3 went NotReady 2 time(s) recently and recovered |

### 1. Node worker-1 is unreachable: its kubelet has not reported status for 9m (Ready=Unknown)

- **Severity:** critical
- **Object:** `node/worker-1`
- **Finding id:** `node.unreachable`

Evidence:

- Ready=Unknown since 2026-01-01T11:51:52Z (8m8s ago); reason NodeStatusUnknown: Kubelet stopped posting node status.
- Last heartbeat 9m ago (2026-01-01T11:51:00Z); the node controller marks a node Unknown after node-monitor-grace-period (default 50s) without a status update or Lease renewal
- Taint node.kubernetes.io/unreachable:NoSchedule added 8m8s ago: new pods without a matching toleration are not scheduled here
- Taint node.kubernetes.io/unreachable:NoExecute added 8m3s ago: pods without a matching toleration are evicted, and pods with the default 300s toleration are evicted 5m after the taint was added (that time has passed)
- Pods on the node: 4 active, 2 terminating
- Event NodeNotReady x1, last 8m8s ago: Node worker-1 status is now: NodeNotReady

Next steps (read-only unless marked HUMAN-RUN):

- The control plane has not heard from this node's kubelet: the machine may be down, the kubelet or container runtime may have crashed, or the network between the node and the API server is broken.
- Check the machine in the cloud console or hypervisor, then ask someone with node access: systemctl status kubelet containerd; journalctl -u kubelet --since -30min.
- Pods on an unreachable node stay Terminating until the kubelet confirms; StatefulSet pods are not recreated elsewhere until the node is known to be gone (see references/conditions-and-taints.md, out-of-service).
- Before anyone drains or deletes the node, check what that would break with the k8s-pdb-drain-readiness skill.

### 2. Node worker-2 is NotReady: the container network (CNI) is not ready

- **Severity:** critical
- **Object:** `node/worker-2`
- **Finding id:** `node.not_ready`

Evidence:

- Ready=False since 2026-01-01T11:46:00Z (14m ago); reason KubeletNotReady: container runtime network not ready: NetworkReady=false reason:NetworkPluginNotReady message:Network plugin returns error: cni plugin not initialized
- Last heartbeat 20s ago: the kubelet is running and posting status, and reports itself not ready
- Taint node.kubernetes.io/not-ready:NoSchedule: new pods without a matching toleration are not scheduled here
- Taint node.kubernetes.io/not-ready:NoExecute added 13m55s ago: pods without a matching toleration are evicted, and pods with the default 300s toleration are evicted 5m after the taint was added (that time has passed)
- Pods on the node: 3 active, 1 terminating
- kube-system pods on this node that are not ready: kindnet-g5h6j (CrashLoopBackOff)
- Event NodeNotReady x2, last 13m57s ago: Node worker-2 status is now: NodeNotReady

Next steps (read-only unless marked HUMAN-RUN):

- The container network (CNI) is not ready on this node. Check the CNI DaemonSet pod on it: kubectl get pods -n kube-system -o wide --field-selector spec.nodeName=worker-2, then kubectl logs -n kube-system <cni-pod> --tail=100.
- See the conditions, taints and recent events: kubectl describe node worker-2
- Deployments recreate evicted pods on other nodes; StatefulSet pods are recreated only after their old pod is gone. Before anyone drains or replaces the node, check what that would break with the k8s-pdb-drain-readiness skill.

### 3. Node worker-3 went NotReady 2 time(s) recently and recovered

- **Severity:** medium
- **Object:** `node/worker-3`
- **Finding id:** `node.ready_flapping`

Evidence:

- Ready=True since 2026-01-01T11:41:30Z (18m30s ago)
- Event NodeNotReady x2, last 19m50s ago: Node worker-3 status is now: NodeNotReady
- Event NodeReady x2, last 18m30s ago: Node worker-3 status is now: NodeReady

Next steps (read-only unless marked HUMAN-RUN):

- Repeated NotReady periods usually come from kubelet or runtime restarts, CPU or memory starvation on the node, or a flaky network path to the API server.
- Correlate with Rebooted, SystemOOM and EvictionThresholdMet events and with node CPU and memory usage; ask someone with node access for journalctl -u kubelet around those times.

### Notes

- Analyzed 3 node(s): 1 Ready, 2 NotReady or Unknown, 0 cordoned.
- API server v1.37.0. Kubelet versions: v1.37.0 (3 node(s)).
- node/worker-1: Unknown, kubelet v1.37.0, 4 pod(s) of 110; CPU requests 550m (14%), limits 1.6 (40%) of 3.9 allocatable; memory requests 562Mi (3%), limits 1Gi (7%) of 14.5Gi allocatable
- node/worker-2: NotReady, kubelet v1.37.0, 3 pod(s) of 110; CPU requests 600m (15%), limits 1.1 (28%), usage 380m (9%) of 3.9 allocatable; memory requests 1Gi (7%), limits 1Gi (7%), usage 2.1Gi (15%) of 14.5Gi allocatable
- node/worker-3: Ready, kubelet v1.37.0, 3 pod(s) of 110; CPU requests 350m (8%), limits 1.1 (28%), usage 612m (15%) of 3.9 allocatable; memory requests 306Mi (2%), limits 562Mi (3%), usage 4Gi (27%) of 14.5Gi allocatable
