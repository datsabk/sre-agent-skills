# Kubelet and kube-proxy version skew

Summary of the upstream
[version skew policy](https://kubernetes.io/releases/version-skew-policy/):

| Component | Relative to kube-apiserver | Other rules |
|---|---|---|
| kubelet | Must not be newer. May be up to 3 minor versions older (kubelets older than v1.25: 2). | |
| kube-proxy | Must not be newer. May be up to 3 minor versions older (kube-proxy older than v1.25: 2). | Within 3 minor versions (older or newer) of the kubelet on the same node (2 below v1.25). |
| kube-controller-manager, kube-scheduler, cloud-controller-manager | Must not be newer; may be 1 minor version older. | |
| kubectl | Within 1 minor version, older or newer. | |

Consequences:

- **Upgrade order:** control plane first, then nodes. A kubelet newer than the API server may use
  fields and behavior the API server does not have.
- **HA control planes:** while API servers are mid-upgrade, the oldest one sets the ceiling. The
  script reads `/version` from whichever API server answered, so during a control-plane upgrade the
  real allowed range can be narrower than the report says.
- **Planning:** a kubelet 3 minor versions behind is still supported, but the next control-plane
  upgrade makes it unsupported. Upgrade the nodes first.

## How the script reads versions

- **API server:** `serverVersion.gitVersion` from `kubectl version -o json`. Since compatibility
  versions were introduced, `/version` can also report `emulationMajor`/`emulationMinor`; the script
  notes when the emulated version differs from the binary version and compares against the binary.
- **kubelet:** `status.nodeInfo.kubeletVersion`. Provider suffixes (`v1.33.4-eks-1`, `v1.33.4+k3s1`)
  are ignored; only major and minor versions count.
- **kube-proxy:** the image tag of the kube-proxy pod on the node (`registry.k8s.io/kube-proxy:v1.37.0`),
  for the nodes whose pods were read. `status.nodeInfo.kubeProxyVersion` is deprecated: the kubelet
  only ever copied its own version into it, and with the `DisableNodeKubeProxyVersion` feature gate
  (on by default since v1.33, locked on since v1.36) it is empty. Clusters that replace kube-proxy
  (for example with an eBPF dataplane) have no kube-proxy pod, so there is nothing to check.

Read-only commands:

```bash
kubectl version -o json
kubectl get nodes -o custom-columns=NAME:.metadata.name,KUBELET:.status.nodeInfo.kubeletVersion,RUNTIME:.status.nodeInfo.containerRuntimeVersion
kubectl get daemonset kube-proxy -n kube-system -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'
```
