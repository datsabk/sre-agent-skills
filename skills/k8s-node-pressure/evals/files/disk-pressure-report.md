## Node pressure

Context: `kind-sre-agent-skills` · Scope: all nodes · Generated: 2026-01-01T12:00:00Z · Replay of a saved capture

**4 problem(s) found.**

| # | Severity | Object | Finding |
|---|---|---|---|
| 1 | high | node/worker-1 | Node worker-1 reports DiskPressure: the kubelet is reclaiming disk and evicting pods |
| 2 | high | node/worker-1 | 3 pod(s) were evicted from node worker-1 because it ran low on disk (ephemeral storage) |
| 3 | medium | node/worker-1 | 1 pod(s) were evicted from node worker-1 because they exceeded their own ephemeral-storage limit or emptyDir sizeLimit (not node pressure) |
| 4 | medium | node/worker-1 | Image garbage collection on node worker-1 cannot free enough disk space |

### 1. Node worker-1 reports DiskPressure: the kubelet is reclaiming disk and evicting pods

- **Severity:** high
- **Object:** `node/worker-1`
- **Finding id:** `node.disk_pressure`

Evidence:

- DiskPressure=True since 2026-01-01T11:35:00Z (25m ago); reason KubeletHasDiskPressure: kubelet has disk pressure
- Ephemeral storage allocatable: 17.2Gi (capacity 19.2Gi)
- Taint node.kubernetes.io/disk-pressure:NoSchedule: new pods without a matching toleration are not scheduled here
- Event EvictionThresholdMet x4, last 8m ago: Attempting to reclaim ephemeral-storage
- Event NodeHasDiskPressure x1, last 25m ago: Node worker-1 status is now: NodeHasDiskPressure
- Pods evicted for ephemeral storage: 3 (see node.evicted_ephemeral_storage)

Next steps (read-only unless marked HUMAN-RUN):

- The kubelet first deletes unused images and dead containers, then evicts pods by ephemeral-storage usage (container logs, writable layers, emptyDir) until nodefs/imagefs are back above their thresholds (defaults nodefs.available<10%, imagefs.available<15%).
- Image garbage collection could not free enough space (see node.image_gc_failed), so unused images are not what fills the disk.
- Ask someone with node access to see what fills the disk (read-only): df -h /var/lib/kubelet /var/lib/containerd /var/log; du -sh /var/log/pods/* | sort -h | tail; crictl images.
- Set ephemeral-storage requests and limits, and sizeLimit on emptyDir volumes, for the pods that write the most to local disk.

### 2. 3 pod(s) were evicted from node worker-1 because it ran low on disk (ephemeral storage)

- **Severity:** high
- **Object:** `node/worker-1`
- **Finding id:** `node.evicted_ephemeral_storage`

Evidence:

- Evictions: 3, latest 8m ago
- Eviction threshold: 1.9Gi must stay available; 1.7Gi was available
- shop/report-gen-58d7c6b4f9-w2e3r (Deployment report-gen): container report used 2Gi, no request, 8m ago
- shop/cache-warmer-7a8b9c0d1-vwxyz: container warmer used 3Gi, no request, 13m ago (pod object already deleted; from its event)
- shop/log-shipper-5f6a7b8c9-abcde (Deployment log-shipper): container shipper used 6Gi, no request, 20m ago

Next steps (read-only unless marked HUMAN-RUN):

- Ephemeral-storage usage counts container logs, writable layers and emptyDir volumes; pods using the most above their ephemeral-storage request are evicted first.
- Set ephemeral-storage requests and limits, and sizeLimit on emptyDir volumes, for the pods that write the most to local disk.
- List evicted pods: kubectl get events -A --field-selector reason=Evicted --sort-by=.lastTimestamp

### 3. 1 pod(s) were evicted from node worker-1 because they exceeded their own ephemeral-storage limit or emptyDir sizeLimit (not node pressure)

- **Severity:** medium
- **Object:** `node/worker-1`
- **Finding id:** `node.evicted_storage_limit`

Evidence:

- Evictions: 1, latest 39m58s ago
- shop/thumbnailer-6c7d8e9f0-qrstu (Deployment thumbnailer): Usage of EmptyDir volume "scratch" exceeds the limit "1Gi", 39m58s ago

Next steps (read-only unless marked HUMAN-RUN):

- These evictions are caused by each pod's own limit, not by the node: raise the limit or make the container write less to local disk (files in the writable layer and emptyDir count; logs are rotated).
- List evicted pods: kubectl get events -A --field-selector reason=Evicted --sort-by=.lastTimestamp

### 4. Image garbage collection on node worker-1 cannot free enough disk space

- **Severity:** medium
- **Object:** `node/worker-1`
- **Finding id:** `node.image_gc_failed`

Evidence:

- Event FreeDiskSpaceFailed x6, last 5m ago: Insufficient free disk space on the node's image filesystem (93% of 19.2 GiB used). Failed to free sufficient space by deleting unused images (freed 0 bytes). Investigate disk usage, as it could be used by active images, logs, volumes, or other data.
- Event ImageGCFailed x5, last 5m ago: Insufficient free disk space on the node's image filesystem (93% of 19.2 GiB used). Failed to free sufficient space by deleting unused images (freed 0 bytes). Investigate disk usage, as it could be used by active images, logs, volumes, or other data.

Next steps (read-only unless marked HUMAN-RUN):

- Image garbage collection freed nothing: every image on the node is in use, so removing images by hand will not help either; the disk is filled by running images, container logs, emptyDir volumes or other files.
- Ask someone with node access (read-only): df -h /var/lib/containerd /var/lib/kubelet /var/log; du -sh /var/log/pods/* | sort -h | tail; crictl images.
- If the image filesystem is too small for the images the node must run, the fix is a larger disk or fewer, smaller images per node.

### Notes

- Analyzed 2 node(s): 2 Ready, 0 NotReady or Unknown, 0 cordoned.
- API server v1.37.0. Kubelet versions: v1.37.0 (2 node(s)).
- node/worker-1: Ready, kubelet v1.37.0, 4 pod(s) of 110; CPU requests 550m (14%), limits 1.6 (40%), usage 812m (20%) of 3.9 allocatable; memory requests 562Mi (3%), limits 1Gi (7%), usage 4.7Gi (32%) of 14.5Gi allocatable
- node/worker-2: Ready, kubelet v1.37.0, 3 pod(s) of 110; CPU requests 350m (8%), limits 1.1 (28%), usage 301m (7%) of 3.9 allocatable; memory requests 306Mi (2%), limits 562Mi (3%), usage 2.6Gi (18%) of 14.5Gi allocatable
