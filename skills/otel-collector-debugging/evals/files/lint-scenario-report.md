## OpenTelemetry Collector config lint

Context: `n/a` · Scope: config otelcol-config.yaml · Generated: 2026-01-01T12:00:00Z · Replay of a saved capture

**7 problem(s) found.**

| # | Severity | Object | Finding |
|---|---|---|---|
| 1 | high | exporter/otlp/blackhole | Exporter otlp/blackhole sends telemetry without TLS to a non-local endpoint |
| 2 | medium | exporter/debug | Exporter debug is defined but not used in any pipeline |
| 3 | medium | extension/zpages | Extension zpages is configured but not enabled in service.extensions |
| 4 | medium | pipeline/traces | memory_limiter is not the first processor in pipeline traces |
| 5 | low | processor/batch | Processor batch is deprecated upstream |
| 6 | low | receiver/otlp | Receiver otlp listens on all network interfaces |
| 7 | low | service.telemetry | Internal metrics are served on all network interfaces |
| 8 | info | exporter/otlp/blackhole | Exporter type otlp is a deprecated alias of otlp_grpc |

### 1. Exporter otlp/blackhole sends telemetry without TLS to a non-local endpoint

- **Severity:** high
- **Object:** `exporter/otlp/blackhole`
- **Finding id:** `otel.tls_insecure_remote`

Evidence:

- Endpoint: blackhole.invalid:4317
- tls.insecure: true (plaintext connection)

Next steps (read-only unless marked HUMAN-RUN):

- Telemetry (and any auth headers) travel in clear text and the backend is not authenticated.
- Proposed (HUMAN-RUN): remove insecure: true, use https:// or set tls.ca_file to the backend CA (mTLS with cert_file/key_file where required). Blast radius: exports from this exporter fail until the backend presents a trusted certificate. Rollback: restore the previous tls block.

### 2. Exporter debug is defined but not used in any pipeline

- **Severity:** medium
- **Object:** `exporter/debug`
- **Finding id:** `otel.unused_component`

Evidence:

- Not referenced by any of: traces
- The collector ignores unused components silently

Next steps (read-only unless marked HUMAN-RUN):

- If data should reach this exporter, add it to the pipeline's exporters list; otherwise remove it.

### 3. Extension zpages is configured but not enabled in service.extensions

- **Severity:** medium
- **Object:** `extension/zpages`
- **Finding id:** `otel.extension_not_enabled`

Evidence:

- Enabled extensions: health_check

Next steps (read-only unless marked HUMAN-RUN):

- Add zpages to service.extensions, or delete its configuration.

### 4. memory_limiter is not the first processor in pipeline traces

- **Severity:** medium
- **Object:** `pipeline/traces`
- **Finding id:** `otel.memory_limiter_not_first`

Evidence:

- Processors: batch -> memory_limiter
- memory_limiter is at position 2

Next steps (read-only unless marked HUMAN-RUN):

- Upstream recommends memory_limiter first, so it refuses data before other processors buffer it and backpressure reaches the receivers.
- Proposed (HUMAN-RUN): move memory_limiter to the front of this pipeline's processors list. Blast radius: this pipeline's processing order. Rollback: restore the previous order.

### 5. Processor batch is deprecated upstream

- **Severity:** low
- **Object:** `processor/batch`
- **Finding id:** `otel.deprecated_component`

Evidence:

- Status in v0.167.0 metadata: deprecated for traces, metrics, logs since 2026-11-24
- Exporter-level batching becomes the default in v0.171.0 and removal of the batch processor is planned for v0.177.0 (upstream migration guide)
- On collectors older than v0.167.0 the batch processor is not deprecated and remains the usual choice

Next steps (read-only unless marked HUMAN-RUN):

- Migration: Use exporter-level batching or the `queue_batch` processor. See the [migration guide](https://opentelemetry.io/blog/2026/collector-batching-migration/).
- Proposed (HUMAN-RUN): remove batch from the pipelines and set sending_queue: {batch: {enabled: true}} on each exporter (raise sending_queue.queue_size, which now holds unbatched requests), or use the queue_batch processor. Blast radius: export request sizes and queue capacity of those exporters. Rollback: restore the batch processor in the pipelines.

### 6. Receiver otlp listens on all network interfaces

- **Severity:** low
- **Object:** `receiver/otlp`
- **Finding id:** `otel.bind_all_interfaces`

Evidence:

- protocols.grpc.endpoint: 0.0.0.0:4317
- Since v0.110.0 (feature gate component.UseLocalHostAsDefaultHost, stable) server endpoints default to localhost; this config opts back in to every interface

Next steps (read-only unless marked HUMAN-RUN):

- Inside a container or pod this is often required, but bind to the specific address instead where possible: ${env:MY_POD_IP}:<port> from the downward API in Kubernetes, or the service name in Docker Compose.
- Limit who can reach the port with a NetworkPolicy, security group or host firewall.

### 7. Internal metrics are served on all network interfaces

- **Severity:** low
- **Object:** `service.telemetry`
- **Finding id:** `otel.bind_all_interfaces`

Evidence:

- service.telemetry.metrics.readers pull prometheus host: 0.0.0.0, port: 8888
- The default host is 127.0.0.1

Next steps (read-only unless marked HUMAN-RUN):

- Needed when something outside the pod or container scrapes the collector; restrict access to the port with a NetworkPolicy or firewall.

### 8. Exporter type otlp is a deprecated alias of otlp_grpc

- **Severity:** info
- **Object:** `exporter/otlp/blackhole`
- **Finding id:** `otel.deprecated_alias`

Evidence:

- v0.167.0 metadata: type otlp_grpc, deprecated_type otlp

Next steps (read-only unless marked HUMAN-RUN):

- Still accepted; rename to otlp_grpc only on collectors that already know the new name (older versions accept only otlp).

### Notes

- Pipelines: traces [otlp] -> [batch, memory_limiter] -> [otlp/blackhole]
- Upstream validate not run (no otelcol-contrib or otelcol on PATH, --no-validate, or a replay).
