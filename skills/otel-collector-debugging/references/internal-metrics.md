# Collector internal metrics

Verified against the opentelemetry.io "Internal telemetry" page and the
`metadata.yaml` of `exporterhelper`, `receiverhelper` and `memorylimiterprocessor`
in opentelemetry-collector v0.167.0.

## Where they are served

- Default: Prometheus pull endpoint on `127.0.0.1:8888/metrics`, level `normal`.
- Configure it with `service.telemetry.metrics.readers`:

  ```yaml
  service:
    telemetry:
      metrics:
        level: normal
        readers:
          - pull:
              exporter:
                prometheus:
                  host: 0.0.0.0   # or ${env:MY_POD_IP}; default 127.0.0.1
                  port: 8888
  ```

- `service.telemetry.metrics.address` is ignored since v0.123.0. Configs that still use
  it silently fall back to `127.0.0.1:8888`, and remote scrapers get nothing.
- `level: none` disables them; queue and receiver/exporter counters are `basic` level.

## Names and version differences

| Variation | Example | When |
|---|---|---|
| No `_total` suffix | `otelcol_exporter_send_failed_spans` | Default; `without_type_suffix: true` applies to manual readers too since v0.152.0 |
| `_total` suffix | `otelcol_exporter_send_failed_spans_total` | `without_type_suffix: false`, and many versions between the OTel SDK switch and v0.152.0 |
| Unit suffixes | `otelcol_process_memory_rss_bytes`, `otelcol_process_uptime_seconds_total` | `without_units: false` |
| Doubled units | `otelcol_exporter_sent_spans__spans__total` | A Prometheus exporter bug in some versions (v0.130.0 known issue); workaround `without_units: true` |
| Legacy memory limiter | `otelcol_processor_refused_spans{processor="memory_limiter"}` | Older processorhelper metrics |
| Current memory limiter | `otelcol_processor_memory_limiter_refused_spans` | Current versions |

`otelcol-health.sh` normalizes all of these. Signals map as: `spans` = traces,
`metric_points` = metrics, `log_records` = logs, `profile_samples` = profiles.

## What each metric tells you

| Metric | Meaning |
|---|---|
| `otelcol_receiver_accepted_<sig>` | Ingested and pushed into the pipeline |
| `otelcol_receiver_refused_<sig>` | Returned to the sender with an error (memory_limiter, full queue with backpressure) |
| `otelcol_receiver_failed_<sig>` | Internal receiver errors (newer versions) |
| `otelcol_exporter_sent_<sig>` | Delivered to the destination |
| `otelcol_exporter_send_failed_<sig>` | Requests that failed after retries; counted once per request |
| `otelcol_exporter_enqueue_failed_<sig>` | Rejected before entering the sending queue: queue full or storage error |
| `otelcol_exporter_queue_size` / `_capacity` | Current and maximum queue occupancy (in the queue's sizer unit, batches by default) |
| `otelcol_process_memory_rss`, `otelcol_process_runtime_heap_alloc_bytes` | Process memory and Go heap |
| `otelcol_process_uptime` | Seconds since start; a decrease between scrapes means a restart |
| `otelcol_scraper_errored_metric_points` | Scraping receivers (host_metrics, prometheus) failing |

The exporterhelper chain is queue -> metrics -> retry -> timeout -> send, so
`send_failed` increases only when retries are exhausted (`max_elapsed_time`,
default 300s) and the data is dropped ("Exporting failed. Dropping data.").

## Log messages (v0.167.0 wording)

| Message | Meaning |
|---|---|
| `Exporting failed. Will retry the request after interval.` | Transient error; data waits in the queue |
| `Exporting failed. Dropping data.` | Retries exhausted; data lost |
| `Exporting failed. Rejecting data.` | No queue (or enqueue failed); error returned upstream |
| `sending queue is full` | Enqueue failed: queue at capacity |
| `Memory usage is above soft limit. Refusing data.` | memory_limiter refuses new data |
| `Memory usage is above hard limit. Forcing a GC.` | Memory is above the hard limit |
| `Error: failed to get config ...` / `invalid configuration` | Startup failure; the process exits |

## PromQL

```promql
# loss: data dropped at the queue
sum by (exporter) (rate(otelcol_exporter_enqueue_failed_spans[5m])) > 0
# export failure ratio
sum by (exporter) (rate(otelcol_exporter_send_failed_spans[5m]))
  / (sum by (exporter) (rate(otelcol_exporter_sent_spans[5m])) + sum by (exporter) (rate(otelcol_exporter_send_failed_spans[5m])))
# queue fill
max by (exporter) (otelcol_exporter_queue_size / otelcol_exporter_queue_capacity) > 0.8
# refused at the edge
sum by (receiver) (rate(otelcol_receiver_refused_spans[5m])) > 0
```
