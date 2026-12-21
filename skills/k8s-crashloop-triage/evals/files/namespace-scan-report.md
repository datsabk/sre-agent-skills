## CrashLoop triage

Context: `kind-sre-agent-skills` · Scope: namespace shop · Generated: 2026-01-01T12:00:00Z · Replay of a saved capture

**2 problem(s) found.**

| # | Severity | Object | Finding |
|---|---|---|---|
| 1 | high | pod/shop/orders-8a9b0c1d2-zx12c init-container/wait-for-db | Application exits with an error (exit 1) |
| 2 | high | pod/shop/payments-api-6d8f9c7b5-abcde container/app | Container is killed for exceeding its memory limit (OOMKilled) |
| 3 | info | pod/shop/cart-5d4c8b7f6-h2k9p container/app | Container restarted 1 time(s); it is healthy now |

### 1. Application exits with an error (exit 1)

- **Severity:** high
- **Object:** `pod/shop/orders-8a9b0c1d2-zx12c init-container/wait-for-db`
- **Finding id:** `crashloop.app_error`

Evidence:

- State: waiting (CrashLoopBackOff), restarts: 7
- Last termination: reason=Error exitCode=1, 3m29s ago
- Ran for 31s before exiting

Log excerpt (redacted):

```text
waiting for postgres at db:5432
waiting for postgres at db:5432
Error: could not connect to postgres at db:5432: connection refused
```

Next steps (read-only unless marked HUMAN-RUN):

- Read the log excerpt; then the full previous logs: kubectl logs orders-8a9b0c1d2-zx12c -n shop -c wait-for-db --previous --tail=100
- Look for missing configuration, unreachable dependencies or failed migrations in the excerpt.

### 2. Container is killed for exceeding its memory limit (OOMKilled)

- **Severity:** high
- **Object:** `pod/shop/payments-api-6d8f9c7b5-abcde container/app`
- **Finding id:** `crashloop.oom_killed`

Evidence:

- State: waiting (CrashLoopBackOff), restarts: 3
- Last termination: reason=OOMKilled exitCode=137, 7m30s ago
- Ran for 12m30s before exiting

Log excerpt (redacted):

```text
2026-01-01T11:52:29Z INFO processed 18234 payments
```

Next steps (read-only unless marked HUMAN-RUN):

- Run the k8s-oom-forensics skill to compare the limit with the working set, runtime heap settings and node pressure.

Related skill: `k8s-oom-forensics`

### 3. Container restarted 1 time(s); it is healthy now

- **Severity:** info
- **Object:** `pod/shop/cart-5d4c8b7f6-h2k9p container/app`
- **Finding id:** `crashloop.restarted_previously`

Evidence:

- Last termination: reason=Error exitCode=143, 2d4h ago

### Notes

- Scanned 3 pod(s) and 4 container(s); 2 need attention.
