# Runtime memory settings vs container limits

A container's memory limit covers **everything** the process uses: heap, stacks,
native allocations, memory-mapped files and the page cache that counts toward the
working set. Leave headroom outside the managed heap.

| Runtime | Setting | Rule of thumb |
|---|---|---|
| JVM (11+) | `-XX:MaxRAMPercentage` (container-aware) or `-Xmx` | Heap about 70-75% of the limit. Metaspace, code cache, thread stacks (about 1 MiB each) and direct buffers (`-XX:MaxDirectMemorySize`) live outside the heap. Never set `-Xmx` at or above the limit. |
| Go (1.19+) | `GOMEMLIMIT` | Set to about 90% of the limit so the garbage collector works harder before the kernel kills the process. `GOGC` alone does not know the limit. |
| Node.js | `--max-old-space-size` (MiB) | About 75% of the limit. Newer Node.js versions read the cgroup limit, but an explicit value overrides it. |
| Python | none built in | Memory grows with objects and fragmentation; watch for unbounded caches and large dataframes. Consider multiple smaller workers. |
| .NET | `DOTNET_GCHeapHardLimit` or `DOTNET_GCHeapHardLimitPercent` | The default heap hard limit is 75% of the container limit. |

## Patterns

- **Killed minutes after start, usage close to the limit**: the limit is too small for the steady state. Right-size it.
- **Killed after hours or days, low usage after restart**: a leak, or periodic batch spikes. Graph the working set; a sawtooth that rises until the kill is a leak.
- **Killed during traffic peaks**: per-request memory times concurrency exceeds the limit. Cap concurrency or add replicas.
- **Sidecars**: each container has its own limit, so the sidecar can be the one OOM-killed. Check which container the finding names.
