## OOM forensics

Context: `kind-sre-agent-skills` · Scope: namespace shop · Generated: 2026-01-01T12:00:00Z · Replay of a saved capture

**2 problem(s) found.**

| # | Severity | Object | Finding |
|---|---|---|---|
| 1 | high | pod/shop/payments-api-6d8f9c7b5-abcde container/app | Container is OOM-killed by its own memory limit (256Mi) |
| 2 | high | pod/shop/payments-api-6d8f9c7b5-abcde container/app | JVM maximum heap (-Xmx 512Mi) does not fit in the memory limit (256Mi) |

### 1. Container is OOM-killed by its own memory limit (256Mi)

- **Severity:** high
- **Object:** `pod/shop/payments-api-6d8f9c7b5-abcde container/app`
- **Finding id:** `oom.container_limit`

Evidence:

- Memory limit: 256Mi, request: 128Mi, QoS: Burstable
- Last OOM kill: 7m30s ago, after running 12m30s; restarts: 3
- Current working set: 241Mi (94% of the limit)

Next steps (read-only unless marked HUMAN-RUN):

- The working set is already 94% of the limit shortly after a restart: the limit is too low for this workload, or memory grows fast.
- Check runtime heap settings against the limit (JVM -Xmx or MaxRAMPercentage, Go GOMEMLIMIT, Node.js --max-old-space-size).
- Proposed (HUMAN-RUN): kubectl set resources deployment/payments-api -n shop -c app --limits=memory=384Mi (1.5x). Blast radius: rolling restart of every replica. Rollback: kubectl rollout undo deployment/payments-api -n shop

### 2. JVM maximum heap (-Xmx 512Mi) does not fit in the memory limit (256Mi)

- **Severity:** high
- **Object:** `pod/shop/payments-api-6d8f9c7b5-abcde container/app`
- **Finding id:** `oom.heap_exceeds_limit`

Evidence:

- JVM options: -Xmx512m -XX:+UseG1GC
- Memory limit: 256Mi, request: 128Mi, QoS: Burstable

Next steps (read-only unless marked HUMAN-RUN):

- Keep the heap well below the limit (about 70-75%) to leave room for metaspace, threads and direct buffers; prefer -XX:MaxRAMPercentage=70 over a fixed -Xmx.

### Notes

- Analyzed 1 pod(s) on 1 node(s).
