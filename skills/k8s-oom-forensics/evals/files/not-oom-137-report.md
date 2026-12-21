## OOM forensics

Context: `kind-sre-agent-skills` · Scope: namespace shop · Generated: 2026-01-01T12:00:00Z · Replay of a saved capture

**1 problem(s) found.**

| # | Severity | Object | Finding |
|---|---|---|---|
| 1 | medium | pod/shop/api-5f6d7c8b9-k8s2m container/app | Exit code 137 without OOMKilled: the container was SIGKILLed, but not for memory |

### 1. Exit code 137 without OOMKilled: the container was SIGKILLed, but not for memory

- **Severity:** medium
- **Object:** `pod/shop/api-5f6d7c8b9-k8s2m container/app`
- **Finding id:** `oom.not_oom_137`

Evidence:

- Last termination: reason=Error exitCode=137; restarts: 4
- Memory limit: 512Mi, request: 256Mi, QoS: Burstable
- Current working set: unknown (metrics API unavailable)

Next steps (read-only unless marked HUMAN-RUN):

- Exit 137 without the OOMKilled reason usually means a liveness probe kill or an external SIGKILL; run k8s-crashloop-triage.

Related skill: `k8s-crashloop-triage`

### Notes

- Analyzed 1 pod(s) on 1 node(s).
- Metrics API data was not available, so working-set comparisons were skipped.
- No OOM kills or memory evictions found in the selected pods.
