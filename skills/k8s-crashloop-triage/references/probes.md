# Probes and restarts

| Probe | On failure | Use it for |
|---|---|---|
| startupProbe | Container is killed and restarted when `failureThreshold x periodSeconds` elapses without success | Slow starts. Liveness and readiness are disabled until it succeeds. |
| livenessProbe | Container is killed (SIGTERM, then SIGKILL after `terminationGracePeriodSeconds`) after `failureThreshold` consecutive failures | Detecting a hung process that cannot recover by itself |
| readinessProbe | Pod is removed from Service endpoints; no restart | Temporarily refusing traffic (warming up, overloaded, dependency down) |

## Common mistakes

- **Liveness checks a dependency.** If `/healthz` fails when the database is slow, every replica restarts at once and the outage gets worse. Liveness should check only the process itself; put dependency checks in readiness.
- **`initialDelaySeconds` used for slow starts.** A fixed delay is either too short (kills during start) or too long (slow recovery). Use a startupProbe: `failureThreshold: 30, periodSeconds: 10` allows up to 5 minutes.
- **`timeoutSeconds: 1` on a busy app.** Garbage collection pauses or CPU throttling push responses past one second, so probes fail under load. Measure first, then raise the timeout.
- **Same endpoint for liveness and readiness.** A dependency outage then kills pods instead of just draining them.

## Reading probe evidence

- `Liveness probe failed: HTTP probe failed with statuscode: 500`: the endpoint answered with an error, so the app is up but reports itself unhealthy. Read its logs.
- `... context deadline exceeded (Client.Timeout exceeded while awaiting headers)`: the endpoint did not answer within `timeoutSeconds`.
- `... connect: connection refused`: nothing listens on the port yet (slow start or wrong port).
- An event like `Container app failed liveness probe, will be restarted`, followed by exit 137, means the process ignored SIGTERM until the grace period expired.
