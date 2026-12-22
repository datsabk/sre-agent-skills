# Kubelet evictions, disk and PIDs

## Eviction signals and default thresholds

Upstream kubelet defaults for hard eviction on Linux (`evictionHard`):

| Signal | Default | Condition | Resource in messages |
|---|---|---|---|
| `memory.available` | `<100Mi` | `MemoryPressure` | `memory` |
| `nodefs.available` | `<10%` | `DiskPressure` | `ephemeral-storage` |
| `nodefs.inodesFree` | `<5%` | `DiskPressure` | `inodes` |
| `imagefs.available` | `<15%` | `DiskPressure` | `ephemeral-storage` |
| `imagefs.inodesFree` | `<5%` | `DiskPressure` | `inodes` |
| `pid.available` | none | `PIDPressure` | `pids` |

`pid.available` has no upstream default, so `PIDPressure` only appears where a distribution or
the cluster operator configured it. Managed offerings often change these thresholds and add
soft-eviction thresholds; read the node's kubelet configuration when exact numbers matter.

## What the kubelet does under pressure

1. Records `EvictionThresholdMet` ("Attempting to reclaim memory" / "ephemeral-storage" / "pids").
2. For disk, first reclaims node-level resources: deletes dead containers and unused images.
3. Evicts pods one at a time, ranking BestEffort and Burstable pods whose usage exceeds their
   request first, then by priority, then by usage above request. Guaranteed pods and pods under
   their request go last.
4. Sets the pod to `Failed` with `reason: Evicted`, adds a `DisruptionTarget` condition with reason
   `TerminationByKubelet`, and records an `Evicted` Warning event. The event carries the annotations
   `starved_resource`, `offending_containers` and `offending_containers_usage`.
5. While the pressure condition is `True`, rejects new pods at admission with the message
   `The node had condition: [DiskPressure].` (BestEffort pods only, when memory is the sole pressure).

Eviction message formats (from the kubelet source):

| Message | Meaning |
|---|---|
| `The node was low on resource: memory. Threshold quantity: 100Mi, available: 61440Ki. Container importer was using 1258291Ki, request is 0, has larger consumption of memory.` | Node-pressure eviction; the container was above its request. |
| `The node had condition: [PIDPressure].` | Rejected at admission because the node was under pressure. |
| `Container app exceeded its local ephemeral storage limit "500Mi".` | The container's own ephemeral-storage limit (not node pressure). |
| `Pod ephemeral local storage usage exceeds the total limit of containers 1Gi.` | The pod's summed ephemeral-storage limit (not node pressure). |
| `Usage of EmptyDir volume "scratch" exceeds the limit "1Gi".` | An emptyDir `sizeLimit` (not node pressure). |

Evicted pods stay as `Failed` objects until something deletes them, so old evictions can linger
for days; events normally expire after about an hour. The script dates each eviction from the
`DisruptionTarget` condition, the container termination time or the event.

## Disk: what fills a node

Ephemeral storage on `nodefs` (usually `/var/lib/kubelet` and `/var/log`) and `imagefs` (the
runtime's image store, often `/var/lib/containerd`) holds:

- **Container logs** under `/var/log/pods`, rotated by the kubelet (`containerLogMaxSize` 10Mi,
  `containerLogMaxFiles` 5 by default). Files an app writes inside its container are not rotated.
- **Writable container layers**: everything a container writes outside volumes.
- **emptyDir volumes** without `medium: Memory`.
- **Images**: removed by image garbage collection when disk usage passes
  `imageGCHighThresholdPercent` (85), down to `imageGCLowThresholdPercent` (80); images younger
  than `imageMinimumGCAge` (2m) or used by any container are kept.

`FreeDiskSpaceFailed` and, after repeated failures, `ImageGCFailed` mean image GC could not reach
the low threshold. Current kubelets say so explicitly ("Insufficient free disk space on the node's
image filesystem (93% of 19.2 GiB used). Failed to free sufficient space by deleting unused images
(freed 0 bytes)..."); older ones say "Failed to garbage collect required amount of images.
Attempted to free N bytes, but only found 0 bytes eligible to free." Either way, deleting images by
hand frees nothing more: find the other consumer.

`InvalidDiskCapacity` ("invalid capacity 0 on image filesystem") right after a kubelet start is
benign: image stats were not ready yet.

Read-only checks for someone with node access:

```bash
df -h /var/lib/kubelet /var/lib/containerd /var/log
df -i /var/lib/kubelet /var/lib/containerd
du -sh /var/log/pods/* 2>/dev/null | sort -h | tail -20
du -sh /var/lib/kubelet/pods/*/volumes/kubernetes.io~empty-dir/* 2>/dev/null | sort -h | tail -20
crictl images
crictl stats
```

Fixes, in order of preference: ephemeral-storage requests and limits on heavy writers, `sizeLimit`
on emptyDir volumes, logging to stdout instead of files, larger node disks, and fewer or smaller
images per node. Removing unused images by hand only helps when image GC is not running:

```bash
# HUMAN-RUN: on the node itself, remove images that no container uses
crictl rmi --prune
```

Blast radius: every image not used by a container on the node is deleted; the next pod that needs one pulls it again (slower starts, registry load).
Rollback: none needed; images are pulled again on demand.

## Memory: node-level OOM

- `SystemOOM` events ("System OOM encountered, victim process: java, pid: 48211") are recorded by
  the kubelet when the kernel OOM killer runs for the whole node rather than for one cgroup's
  limit. They point at pods without memory limits, limits that add up to more than the node has,
  or memory used outside pods.
- A container killed for its own limit shows `OOMKilled` in its status and no `SystemOOM` event;
  analyze it with `k8s-oom-forensics`.
- Memory limits above allocatable are legal (overcommit). The scheduler only reserves requests, so
  requests far below real usage are what lets a node run out of memory.

## PIDs

`podPidsLimit` in the kubelet configuration (default unlimited) caps processes and threads per
pod, so one runaway workload cannot exhaust the node. Read-only checks for someone with node
access: `cat /proc/sys/kernel/pid_max`, `ps -e --no-headers | wc -l`, and
`ps -e -o pid,nlwp,comm --sort=-nlwp | head` for the processes with the most threads.
