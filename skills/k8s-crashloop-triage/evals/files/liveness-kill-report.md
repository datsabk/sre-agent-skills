## CrashLoop triage

Context: `kind-sre-agent-skills` · Scope: namespace shop · Generated: 2026-01-01T12:00:00Z · Replay of a saved capture

**1 problem(s) found.**

| # | Severity | Object | Finding |
|---|---|---|---|
| 1 | high | pod/shop/api-5f6d7c8b9-k8s2m container/app | Container is killed after failing its liveness probe |

### 1. Container is killed after failing its liveness probe

- **Severity:** high
- **Object:** `pod/shop/api-5f6d7c8b9-k8s2m container/app`
- **Finding id:** `crashloop.liveness_kill`

Evidence:

- State: waiting (CrashLoopBackOff), restarts: 4
- Last termination: reason=Error exitCode=137, 1m19s ago
- Ran for 41s before exiting
- Liveness probe: httpGet /healthz port 8080 initialDelaySeconds=5 periodSeconds=10 timeoutSeconds=1 failureThreshold=3
- Latest probe failure: Liveness probe failed: HTTP probe failed with statuscode: 500 (x12)

Log excerpt (redacted):

```text
2026-01-01T11:58:01Z INFO starting api on :8080
2026-01-01T11:58:02Z INFO connecting to cache at cache:6379
2026-01-01T11:58:12Z WARN cache not reachable, retrying
2026-01-01T11:58:22Z WARN cache not reachable, retrying
```

Next steps (read-only unless marked HUMAN-RUN):

- If the app is slow to start, add a startupProbe instead of raising initialDelaySeconds.
- Make the liveness endpoint check only the process itself, not downstream dependencies.
- Read the logs before each kill: kubectl logs api-5f6d7c8b9-k8s2m -n shop -c app --previous --tail=100

### Notes

- Scanned 1 pod(s) and 1 container(s); 1 need attention.
