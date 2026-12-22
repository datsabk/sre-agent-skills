## OpenTelemetry Collector health

Context: `kind-sre-agent-skills` · Scope: namespace observability · Generated: 2026-01-01T12:00:00Z · Replay of a saved capture

**6 problem(s) found.**

| # | Severity | Object | Finding |
|---|---|---|---|
| 1 | critical | pod/observability/otel-gateway-7f9a1b2c3-m8n7q container/otc-container | Collector logs show a startup or configuration error |
| 2 | high | pod/observability/otel-gateway-6d5f8c7b9-k2x4p container/otc-container | Collector logs show failing exports that are being retried |
| 3 | high | pod/observability/otel-gateway-6d5f8c7b9-k2x4p container/otc-container | Collector logs show memory_limiter soft or hard limit activity |
| 4 | high | pod/observability/otel-gateway-6d5f8c7b9-k2x4p container/otc-container | Collector container was OOM-killed |
| 5 | high | pod/observability/otel-gateway-7f9a1b2c3-m8n7q container/otc-container | Collector container keeps restarting |
| 6 | low | pod/observability/otel-gateway-6d5f8c7b9-k2x4p container/otc-container | GOMEMLIMIT is not set although the container has a memory limit |
| 7 | info | pods | Internal metrics were not read (no --metrics-url) |

### 1. Collector logs show a startup or configuration error

- **Severity:** critical
- **Object:** `pod/observability/otel-gateway-7f9a1b2c3-m8n7q container/otc-container`
- **Finding id:** `otel.log_startup_error`

Evidence:

- Matching lines: 3

Log excerpt (redacted):

```text
Error: failed to get config: cannot unmarshal the configuration: decoding failed due to the following error(s):
'exporters' unknown type: "logging" for id: "logging" (valid values: [debug nop otlp_grpc otlp_http file kafka load_balancing])
2026/01/01 11:57:01 collector server run finished with error: failed to get config: cannot unmarshal the configuration: decoding failed due to the following error(s):
```

Next steps (read-only unless marked HUMAN-RUN):

- The collector exits on configuration errors; run otelcol-lint.sh (and otelcol-contrib validate) on the deployed configuration.

### 2. Collector logs show failing exports that are being retried

- **Severity:** high
- **Object:** `pod/observability/otel-gateway-6d5f8c7b9-k2x4p container/otc-container`
- **Finding id:** `otel.log_export_failed`

Evidence:

- "Exporting failed" lines: 2 in the last 5 log lines
- Components: otlp_grpc/tempo
- Last error: rpc error: code = Unavailable desc = connection error: desc = "transport: Error while dialing: dial tcp 192.0.2.7:4317: connect: connection refused"

Log excerpt (redacted):

```text
2026-01-01T11:58:41.512Z	info	internal/retry_sender.go:139	Exporting failed. Will retry the request after interval.	{"resource": {"service.instance.id": "6f1c2b3a", "service.name": "otelcol-contrib", "service.version": "0.167.0"}, "otelcol.component.id": "otlp_grpc/tempo", "otelcol.component.kind": ...
2026-01-01T11:58:47.034Z	info	internal/retry_sender.go:139	Exporting failed. Will retry the request after interval.	{"resource": {"service.instance.id": "6f1c2b3a", "service.name": "otelcol-contrib", "service.version": "0.167.0"}, "otelcol.component.id": "otlp_grpc/tempo", "otelcol.component.kind": ...
```

Next steps (read-only unless marked HUMAN-RUN):

- Retries hold data in the queue; when they run out (max_elapsed_time, default 300s) the data is dropped. Fix the error shown.

### 3. Collector logs show memory_limiter soft or hard limit activity

- **Severity:** high
- **Object:** `pod/observability/otel-gateway-6d5f8c7b9-k2x4p container/otc-container`
- **Finding id:** `otel.log_memory_limiter`

Evidence:

- Matching lines: 2
- The limiter is refusing data

Log excerpt (redacted):

```text
2026-01-01T11:59:02.250Z	info	memorylimiter@v0.167.0/memorylimiter.go:294	Memory usage is above soft limit. Forcing a GC.	{"resource": {"service.instance.id": "6f1c2b3a", "service.name": "otelcol-contrib", "service.version": "0.167.0"}, "otelcol.component.id": "memory_limiter", "otelcol.component.ki...
2026-01-01T11:59:03.251Z	warn	memorylimiter@v0.167.0/memorylimiter.go:303	Memory usage is above soft limit. Refusing data.	{"resource": {"service.instance.id": "6f1c2b3a", "service.name": "otelcol-contrib", "service.version": "0.167.0"}, "otelcol.component.id": "memory_limiter", "otelcol.component.k...
```

Next steps (read-only unless marked HUMAN-RUN):

- Memory is near the configured limit; data gets refused. Look for a growing queue (failing backend) or scale out.

### 4. Collector container was OOM-killed

- **Severity:** high
- **Object:** `pod/observability/otel-gateway-6d5f8c7b9-k2x4p container/otc-container`
- **Finding id:** `otel.pod_oom_killed`

Evidence:

- Restarts: 4
- Memory limit: 512Mi
- Last OOM kill: 8m20s ago
- GOMEMLIMIT: not set

Next steps (read-only unless marked HUMAN-RUN):

- A collector should refuse data (memory_limiter) before the kernel kills it: memory_limiter first in every pipeline with limit_percentage about 80, and GOMEMLIMIT about 80% of the limit.
- Run the k8s-oom-forensics skill for limit vs working set and node pressure.

Related skill: `k8s-oom-forensics`

### 5. Collector container keeps restarting

- **Severity:** high
- **Object:** `pod/observability/otel-gateway-7f9a1b2c3-m8n7q container/otc-container`
- **Finding id:** `otel.pod_restarting`

Evidence:

- Restarts: 6
- Last termination: reason=Error exitCode=1
- State: waiting (CrashLoopBackOff)

Log excerpt (redacted):

```text
2026-01-01T11:57:00.410Z	info	service@v0.167.0/service.go:198	Setting up own telemetry...
Error: failed to get config: cannot unmarshal the configuration: decoding failed due to the following error(s):
'exporters' unknown type: "logging" for id: "logging" (valid values: [debug nop otlp_grpc otlp_http file kafka load_balancing])
2026/01/01 11:57:01 collector server run finished with error: failed to get config: cannot unmarshal the configuration: decoding failed due to the following error(s):
```

Next steps (read-only unless marked HUMAN-RUN):

- Read the previous logs; a configuration error stops the collector at startup (validate the config with otelcol-lint.sh).
- Run the k8s-crashloop-triage skill for exit codes and probe kills.

Related skill: `k8s-crashloop-triage`

### 6. GOMEMLIMIT is not set although the container has a memory limit

- **Severity:** low
- **Object:** `pod/observability/otel-gateway-6d5f8c7b9-k2x4p container/otc-container`
- **Finding id:** `otel.gomemlimit_unset`

Evidence:

- Memory limit: 512Mi

Next steps (read-only unless marked HUMAN-RUN):

- Upstream recommends GOMEMLIMIT at about 80% of the hard memory limit, so the Go garbage collector works harder before the kernel OOM-kills the process.
- Proposed (HUMAN-RUN): set env GOMEMLIMIT (for example 409MiB) on the collector container. Blast radius: a rolling restart of the collector pods. Rollback: remove the variable.

### 7. Internal metrics were not read (no --metrics-url)

- **Severity:** info
- **Object:** `pods`
- **Finding id:** `otel.metrics_not_collected`

Evidence:

- The script cannot reach pod ports itself: port-forward is outside the read-only allowlist

Next steps (read-only unless marked HUMAN-RUN):

- Proposed (HUMAN-RUN): kubectl port-forward -n observability pod/otel-gateway-6d5f8c7b9-k2x4p 8888:8888, then rerun with --metrics-url http://127.0.0.1:8888/metrics. Blast radius: a local tunnel to one pod (needs pods/portforward permission). Rollback: stop the port-forward with Ctrl-C.

### Notes

- Collector pods: 2; restarts: 10
