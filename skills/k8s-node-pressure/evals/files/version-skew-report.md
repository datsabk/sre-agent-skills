## Node pressure

Context: `kind-sre-agent-skills` · Scope: all nodes · Generated: 2026-01-01T12:00:00Z · Replay of a saved capture

**4 problem(s) found.**

| # | Severity | Object | Finding |
|---|---|---|---|
| 1 | high | node/worker-1 | Kubelet v1.38.1 is newer than the API server (v1.37.0), which the version skew policy does not support |
| 2 | high | node/worker-2 | Kubelet v1.33.5 is 4 minor versions older than the API server (v1.37.0); at most 3 are supported |
| 3 | medium | node/worker-2 | kube-proxy v1.33.5 is outside the supported version skew: it is 4 minor versions older than the API server (v1.37.0); at most 3 are supported |
| 4 | medium | node/worker-3 | kube-proxy v1.38.0 is outside the supported version skew: it is newer than the API server (v1.37.0) |
| 5 | info | node/worker-1 | Other Warning events on node worker-1: InvalidDiskCapacity |

### 1. Kubelet v1.38.1 is newer than the API server (v1.37.0), which the version skew policy does not support

- **Severity:** high
- **Object:** `node/worker-1`
- **Finding id:** `node.kubelet_version_skew`

Evidence:

- Nodes: worker-1
- API server: v1.37.0; kubelet: v1.38.1

Next steps (read-only unless marked HUMAN-RUN):

- The kubelet must never be newer than kube-apiserver: upgrade the control plane first, then the nodes. A newer kubelet may rely on API fields and behavior the API server does not have.
- Proposed (HUMAN-RUN): finish the control-plane upgrade, or replace these nodes with the control-plane version. Blast radius: pods on the replaced nodes are rescheduled. Rollback: keep the old node pool until the new one is healthy.

### 2. Kubelet v1.33.5 is 4 minor versions older than the API server (v1.37.0); at most 3 are supported

- **Severity:** high
- **Object:** `node/worker-2`
- **Finding id:** `node.kubelet_version_skew`

Evidence:

- Nodes: worker-2
- API server: v1.37.0; kubelet: v1.33.5
- Policy: the kubelet may be up to 3 minor versions older than kube-apiserver (2 for kubelets older than v1.25), and never newer

Next steps (read-only unless marked HUMAN-RUN):

- Upgrade these nodes (usually by replacing the node pool) before the control plane is upgraded again; check what draining them would break with the k8s-pdb-drain-readiness skill.

### 3. kube-proxy v1.33.5 is outside the supported version skew: it is 4 minor versions older than the API server (v1.37.0); at most 3 are supported

- **Severity:** medium
- **Object:** `node/worker-2`
- **Finding id:** `node.kube_proxy_version_skew`

Evidence:

- Nodes: worker-2
- kube-proxy image: registry.k8s.io/kube-proxy:v1.33.5
- Kubelet: v1.33.5; API server: v1.37.0

Next steps (read-only unless marked HUMAN-RUN):

- kube-proxy must not be newer than kube-apiserver, may be up to 3 minor versions older (2 below v1.25), and must stay within 3 minor versions of the kubelet on the same node.
- Align the kube-proxy DaemonSet (or add-on) version with the control plane: kubectl get daemonset kube-proxy -n kube-system -o jsonpath='{.spec.template.spec.containers[0].image}'

### 4. kube-proxy v1.38.0 is outside the supported version skew: it is newer than the API server (v1.37.0)

- **Severity:** medium
- **Object:** `node/worker-3`
- **Finding id:** `node.kube_proxy_version_skew`

Evidence:

- Nodes: worker-3
- kube-proxy image: registry.k8s.io/kube-proxy:v1.38.0
- Kubelet: v1.35.2; API server: v1.37.0

Next steps (read-only unless marked HUMAN-RUN):

- kube-proxy must not be newer than kube-apiserver, may be up to 3 minor versions older (2 below v1.25), and must stay within 3 minor versions of the kubelet on the same node.
- Align the kube-proxy DaemonSet (or add-on) version with the control plane: kubectl get daemonset kube-proxy -n kube-system -o jsonpath='{.spec.template.spec.containers[0].image}'

### 5. Other Warning events on node worker-1: InvalidDiskCapacity

- **Severity:** info
- **Object:** `node/worker-1`
- **Finding id:** `node.other_warning_events`

Evidence:

- Event InvalidDiskCapacity x1, last 45m ago: invalid capacity 0 on image filesystem

Next steps (read-only unless marked HUMAN-RUN):

- These are not classified by the script; read them in context: kubectl describe node worker-1

### Notes

- Analyzed 4 node(s): 4 Ready, 0 NotReady or Unknown, 0 cordoned.
- API server v1.37.0. Kubelet versions: v1.33.5 (1 node(s)), v1.35.2 (1 node(s)), v1.37.0 (1 node(s)), v1.38.1 (1 node(s)).
- Kubelet v1.35.2 on worker-3 is 2 minor version(s) older than the API server: supported (at most 3), but upgrade it before the control plane moves further ahead.
- Taint node-role.kubernetes.io/control-plane:NoSchedule on control-plane-1 is expected (it keeps ordinary workloads off control-plane nodes) and is not reported.
- node/control-plane-1: Ready, kubelet v1.37.0, 2 pod(s) of 110; CPU requests 100m (2%), limits 100m (2%), usage 330m (8%) of 3.9 allocatable; memory requests 50Mi (0%), limits 50Mi (0%), usage 2.1Gi (15%) of 14.5Gi allocatable
- node/worker-1: Ready, kubelet v1.38.1, 3 pod(s) of 110; CPU requests 350m (8%), limits 1.1 (28%), usage 251m (6%) of 3.9 allocatable; memory requests 306Mi (2%), limits 562Mi (3%), usage 1.7Gi (12%) of 14.5Gi allocatable
- node/worker-2: Ready, kubelet v1.33.5, 3 pod(s) of 110; CPU requests 600m (15%), limits 1.1 (28%), usage 198m (5%) of 3.9 allocatable; memory requests 1Gi (7%), limits 1Gi (7%), usage 1.5Gi (10%) of 14.5Gi allocatable
- node/worker-3: Ready, kubelet v1.35.2, 3 pod(s) of 110; CPU requests 300m (7%), limits 600m (15%), usage 275m (7%) of 3.9 allocatable; memory requests 306Mi (2%), limits 562Mi (3%), usage 2Gi (13%) of 14.5Gi allocatable
