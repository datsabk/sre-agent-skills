# Memory metrics and eviction

## Which number matters

| Metric | Meaning |
|---|---|
| `container_memory_working_set_bytes` | Usage minus inactive file cache. **This is what the OOM killer and the kubelet eviction logic compare with limits and thresholds**, and what `kubectl top` shows. |
| `container_memory_rss` | Anonymous memory (heap, stacks). Lower than the working set when the page cache is active. |
| `container_memory_cache` | Page cache; reclaimable, but active file pages still count in the working set. |
| `kube_pod_container_resource_limits{resource="memory"}` | The configured limit (from kube-state-metrics). |

Useful queries (Prometheus with cAdvisor and kube-state-metrics):

```promql
# Working set as a fraction of the limit, per container
max by (namespace, pod, container) (container_memory_working_set_bytes{namespace="shop", container!=""})
  / on (namespace, pod, container)
max by (namespace, pod, container) (kube_pod_container_resource_limits{namespace="shop", resource="memory"})

# OOM kills in the last day
increase(kube_pod_container_status_restarts_total{namespace="shop"}[1d])
  and on (namespace, pod, container)
kube_pod_container_status_last_terminated_reason{namespace="shop", reason="OOMKilled"} == 1
```

## OOM kill vs eviction

| | Container OOM kill | Node-pressure eviction |
|---|---|---|
| Who acts | Kernel OOM killer inside the container's cgroup | Kubelet |
| Trigger | Container working set reaches its limit | Node available memory drops below the eviction threshold (default `memory.available<100Mi`) |
| Signal in the API | `lastState.terminated.reason: OOMKilled`, exit 137 | Pod `status.reason: Evicted`, phase `Failed`, an `Evicted` event |
| Order | Only the offending container | BestEffort first, then pods most above their request (also weighted by priority) |
| Fix | Right-size the limit or heap settings; fix leaks | Set requests to real usage; reduce node overcommit; fix the node's memory consumers |

## QoS classes

- **Guaranteed**: every container has requests equal to limits for CPU and memory. Evicted last.
- **Burstable**: some requests set. Evicted by how far usage exceeds the request.
- **BestEffort**: no requests or limits. Evicted first.
