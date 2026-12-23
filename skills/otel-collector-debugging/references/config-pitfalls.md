# Collector configuration pitfalls

Each item below is checked by `otelcol-lint.sh`. Sources: opentelemetry-collector and
-contrib v0.167.0 (component `metadata.yaml`, READMEs, CHANGELOGs) and opentelemetry.io.

## Wiring

- Component IDs are `type[/name]`. A pipeline that references an undefined ID, a
  pipeline without receivers or exporters, or an unknown signal stops the collector at
  startup. Defined but unused components are ignored silently: an exporter that is
  defined but not listed in any pipeline never receives data.
- Every component supports a fixed set of signals (`otelcol-lint.sh` bundles the table
  for the whole contrib distribution). Examples: `prometheus` receiver is metrics-only,
  `zipkin` traces-only, `file_log` logs-only, `tail_sampling` traces-only.
- Connectors are an exporter of one pipeline and a receiver of another, and only for
  supported pairs (`span_metrics`: traces_to_metrics only).
- Extensions do nothing unless listed in `service.extensions`. A missing `health_check`
  breaks probes that call it.

## Memory

- `memory_limiter` should be the first processor in every pipeline, with
  `check_interval: 1s` and `limit_percentage: 80` (spike about 20%) in containers.
- Set `GOMEMLIMIT` to about 80% of the container memory limit.
- The `memory_ballast` extension was removed in v0.109.0; use `GOMEMLIMIT`.

## Batching (changed in v0.167.0)

- The `batch` processor is deprecated since v0.167.0. Exporter-level batching becomes the
  default in v0.171.0 (planned) and the processor is to be removed in v0.177.0 (planned).
- Replacement, per exporter:

  ```yaml
  exporters:
    otlp_grpc/backend:
      sending_queue:
        queue_size: 5000      # the queue now holds unbatched requests: raise it
        batch:
          enabled: true       # defaults: min_size 8192 items, flush_timeout 200ms
  ```

- Use the `queue_batch` processor when batching must happen before another processor
  or be shared by several exporters. Batch processor plus exporter batching in the
  same pipeline is double batching (the collector warns).
- On collectors older than v0.167.0 the batch processor is still the usual choice.

## Queue and retry

- `sending_queue` and `retry_on_failure` are enabled by default for exporterhelper
  exporters such as `otlp_grpc` and `otlp_http`: queue 1000 requests, 10 consumers,
  retries from 5s up to 30s for at most 300s. Explicitly disabling them makes every
  backend blip lose data.
- `load_balancing` disables its own top-level queue, retry and timeout by default;
  only its per-backend `otlp` sub-exporters have them.
- The in-memory queue is lost on restart; `sending_queue.storage: file_storage` makes it
  persistent.

## Network and TLS

- Since v0.110.0 (gate `component.UseLocalHostAsDefaultHost`, stable; beta since
  v0.104.0) server endpoints default to `localhost`. An OTLP receiver without an
  explicit endpoint is unreachable from other pods; bind `${env:MY_POD_IP}:4317` from the
  downward API, or `0.0.0.0:4317` with a NetworkPolicy. In Docker Compose bind to the
  service name.
- `tls.insecure: true` on an exporter means plaintext; `http://` endpoints too.
  `insecure_skip_verify: true` encrypts without authenticating the server.

## Removed and renamed components

| Removed | Release | Use instead |
|---|---|---|
| `logging` exporter | v0.111.0 | `debug` |
| `jaeger`, `jaeger_thrift` exporters | v0.86.0 | `otlp_grpc` / `otlp_http` (Jaeger speaks OTLP) |
| `spanmetrics`, `servicegraph` processors | v0.96.0, v0.94.0 | the connectors |
| `routing` processor | v0.133.0 | `routing` connector |
| `loki` exporter | v0.131.0 | `otlp_http` to Loki's OTLP endpoint |
| `opencensus` receiver/exporter | v0.134.0 | OTLP |
| `memory_ballast` extension | v0.109.0 | `GOMEMLIMIT` |

Renames with deprecated aliases (still accepted): `otlp` -> `otlp_grpc` and
`otlphttp` -> `otlp_http` (v0.144.0), and in contrib `hostmetrics` -> `host_metrics`,
`filelog` -> `file_log`, `k8sattributes` -> `k8s_attributes`, `loadbalancing` ->
`load_balancing`, `spanmetrics` -> `span_metrics`, `prometheusremotewrite` ->
`prometheus_remote_write` and many more. Rename only after upgrading, because older
collectors know only the old names.

## Tail sampling

`tail_sampling` decides per trace after `decision_wait`, so every span of a trace must
reach the same instance. With several replicas behind a normal Service, put a first
tier in front:

```yaml
exporters:
  load_balancing:
    routing_key: traceID
    protocol:
      otlp:
        tls:
          insecure: false
    resolver:
      k8s:
        service: otel-sampler-headless.observability
```

## Debug exporter

`verbosity: detailed` prints every record with all attributes: high CPU and log
volume, and attribute values (possibly personal data) in the collector logs. Use
`basic` (the default) outside short debugging sessions.
