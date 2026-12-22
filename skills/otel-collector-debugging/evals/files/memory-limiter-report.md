## OpenTelemetry Collector health

Context: `n/a` · Scope: metrics http://127.0.0.1:8888/metrics · Generated: 2026-01-01T12:00:00Z · Replay of a saved capture

**3 problem(s) found.**

| # | Severity | Object | Finding |
|---|---|---|---|
| 1 | high | exporter/otlp_http/vendor | Sending queue of exporter otlp_http/vendor is 94% full |
| 2 | high | processor/memory_limiter logs | memory_limiter is refusing logs: the collector is above its memory soft limit |
| 3 | high | receiver/file_log logs | Receiver file_log refuses logs from its senders |

### 1. Sending queue of exporter otlp_http/vendor is 94% full

- **Severity:** high
- **Object:** `exporter/otlp_http/vendor`
- **Finding id:** `otel.exporter_queue_saturated`

Evidence:

- Queue: 940 of 1000 batches
- First scrape: 610 batches

Next steps (read-only unless marked HUMAN-RUN):

- A filling queue means the backend accepts data slower than it arrives; when it is full, data is dropped (enqueue_failed).
- Compare sent and send_failed for this exporter; check backend latency and throttling (429/503) in the collector logs.

### 2. memory_limiter is refusing logs: the collector is above its memory soft limit

- **Severity:** high
- **Object:** `processor/memory_limiter logs`
- **Finding id:** `otel.memory_limiter_refusing`

Evidence:

- refused: +9000 log records in the 30s between the two scrapes (300/s)
- Process RSS: 480Mi
- Go heap in use: 400Mi

Next steps (read-only unless marked HUMAN-RUN):

- The collector protects itself; receivers return errors and senders must retry. Find what holds memory: a growing sending queue (backend down), large batches, or more traffic than one instance can handle.
- Proposed (HUMAN-RUN): scale out the collector or raise its memory limit together with memory_limiter limit_percentage. Blast radius: collector pod resources. Rollback: restore the previous replicas or limits.

### 3. Receiver file_log refuses logs from its senders

- **Severity:** high
- **Object:** `receiver/file_log logs`
- **Finding id:** `otel.receiver_refused`

Evidence:

- refused: +9000 log records in the 30s between the two scrapes (300/s)
- accepted: +15000 (500/s)

Next steps (read-only unless marked HUMAN-RUN):

- Refused data was returned to the sender with an error; senders that do not retry lose it.
- Usual causes: memory_limiter refusing (see memory findings), or a full exporter queue propagating back (enqueue_failed).

### Notes

- Window: 30s between scrapes; collector uptime 1h; metric names without the _total suffix
- Received logs: accepted +15000, refused +9000
- Exported by otlp_http/vendor (logs): sent +12000, send_failed +0, enqueue_failed +0, queue 940/1000
- Process RSS 480Mi, Go heap 400Mi
