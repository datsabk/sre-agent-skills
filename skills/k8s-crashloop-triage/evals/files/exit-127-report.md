## CrashLoop triage

Context: `kind-sre-agent-skills` · Scope: namespace shop · Generated: 2026-01-01T12:00:00Z · Replay of a saved capture

**1 problem(s) found.**

| # | Severity | Object | Finding |
|---|---|---|---|
| 1 | high | pod/shop/web-7c9d8b6f5-x2x9q container/app | Shell cannot find the container command (exit 127) |

### 1. Shell cannot find the container command (exit 127)

- **Severity:** high
- **Object:** `pod/shop/web-7c9d8b6f5-x2x9q container/app`
- **Finding id:** `crashloop.command_not_found`

Evidence:

- State: waiting (CrashLoopBackOff), restarts: 5
- Last termination: reason=Error exitCode=127, 2m50s ago
- Ran for 0s before exiting (fails during startup)
- Command: sh -c start-server --port 8080
- Image: ghcr.io/example/web:2.0.0

Log excerpt (redacted):

```text
sh: start-server: not found
```

Next steps (read-only unless marked HUMAN-RUN):

- Compare command/args with the binaries that exist in the image (a new or slimmer base image may lack them).
- Confirm the image tag is the one you expect: kubectl get pod web-7c9d8b6f5-x2x9q -n shop -o jsonpath='{.spec.containers[*].image}'

### Notes

- Scanned 1 pod(s) and 1 container(s); 1 need attention.
