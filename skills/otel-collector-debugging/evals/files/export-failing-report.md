## OpenTelemetry Collector health

Context: `n/a` · Scope: metrics http://127.0.0.1:8888/metrics · Generated: 2026-01-01T12:00:00Z · Replay of a saved capture

**2 problem(s) found.**

| # | Severity | Object | Finding |
|---|---|---|---|
| 1 | critical | exporter/otlp/blackhole traces | Exporter otlp/blackhole is dropping traces: its sending queue is full |
| 2 | critical | exporter/otlp/blackhole traces | Exporter otlp/blackhole delivers no traces: every send fails |

### 1. Exporter otlp/blackhole is dropping traces: its sending queue is full

- **Severity:** critical
- **Object:** `exporter/otlp/blackhole traces`
- **Finding id:** `otel.exporter_enqueue_failed`

Evidence:

- enqueue_failed: +720 spans in the 30s between the two scrapes (23/s)
- sent: +0, send_failed: +80 in the same window
- Queue: 20 of 20 batches (100%)

Next steps (read-only unless marked HUMAN-RUN):

- Data that cannot enter the queue is lost (or refused back to the sender). The queue fills because the backend is failing or too slow: fix the export errors first.
- Read the export error in the collector logs: kubectl logs <collector-pod> -n <namespace> --tail=200 | grep -E 'Exporting failed|queue is full' (or rerun with --k8s).
- Proposed (HUMAN-RUN): only after the backend is healthy, raise sending_queue.queue_size or num_consumers, or add sending_queue.storage (persistent queue) for outages. Blast radius: collector memory or disk. Rollback: restore the previous sending_queue values.

### 2. Exporter otlp/blackhole delivers no traces: every send fails

- **Severity:** critical
- **Object:** `exporter/otlp/blackhole traces`
- **Finding id:** `otel.exporter_send_failed`

Evidence:

- send_failed: +80 spans in the 30s between the two scrapes (2.6/s)
- sent: +0 (0/s)
- Since start: send_failed 1680, enqueue_failed 41720

Next steps (read-only unless marked HUMAN-RUN):

- send_failed counts requests that failed after retries; the data is dropped (or rejected to the sender when there is no queue).
- The cause is in the exporter's error: look for "Exporting failed" in the collector logs (DNS, connection refused, TLS, 401/403 auth, 413 payload size, 429/503 throttling).
- Check the exporter endpoint and TLS settings with otelcol-lint.sh and test reachability of the backend from the collector's network.

### Notes

- Window: 30s between scrapes; collector uptime 10m30s; metric names carry the _total suffix
- Received traces: accepted +1200, refused +0
- Exported by otlp/blackhole (traces): sent +0, send_failed +80, enqueue_failed +720, queue 20/20
- Process RSS 132Mi, Go heap 52Mi
