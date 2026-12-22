# Reducing cardinality

Order of preference: fix the instrumentation, drop at scrape time, set limits, aggregate for
queries. Every change below is for a human to make in source control.

## At the source

- Keep unbounded values out of labels: user, session, request, order or trace IDs, emails, raw
  URL paths, SQL text, timestamps. Use route templates (`/orders/{id}`), put IDs in logs or
  traces, and link metrics to traces with exemplars.
- Keep histogram labels minimal; every label multiplies the bucket count.

## metric_relabel_configs (after the scrape, before storage)

```yaml
# HUMAN-RUN: examples for one scrape job
metric_relabel_configs:
  - source_labels: [__name__]          # drop a whole metric
    regex: http_request_duration_seconds_bucket
    action: drop
  - action: labeldrop                  # drop a label from every metric of the job
    regex: user_id
  - source_labels: [__name__]          # clear a label on one metric (empty value removes it)
    regex: http_requests_total
    target_label: path
    replacement: ""
    action: replace
  - source_labels: [__name__, le]      # drop unneeded histogram buckets (keep +Inf)
    regex: "http_request_duration_seconds_bucket;(0.0005|0.001|0.0025)"
    action: drop
```

Blast radius: rules and dashboards that select, group by or compute quantiles over the removed data change or go empty; after `labeldrop`, series that differed only by the dropped label collide, Prometheus keeps one sample per timestamp (counted in `prometheus_target_scrapes_sample_duplicate_timestamp_total`) and values become wrong.
Rollback: remove the rules, run `promtool check config`, and reload; dropped samples are gone.

The upstream configuration docs warn that metrics must stay uniquely labeled after `labeldrop` or `labelkeep`.

## Limits (per scrape config)

| Setting | When exceeded |
|---|---|
| `sample_limit` | The entire scrape fails (`up` = 0, nothing stored for that target) |
| `label_limit` | The entire scrape fails |
| `label_name_length_limit`, `label_value_length_limit` | The entire scrape fails |
| `target_limit` | Targets of the job are marked failed without scraping (experimental) |
| `native_histogram_bucket_limit` | Resolution is reduced; the scrape fails if that is not enough |

Set limits about 1.5x above today's largest target (`max by (job) (scrape_samples_post_metric_relabeling)`)
and alert on `up == 0` so a tripped limit is noticed.

## Histograms

- Fewer buckets: pick boundaries around the thresholds you actually query.
- Native histograms (`scrape_native_histograms: true`, stable since Prometheus 3.8) store one
  series per label combination instead of one per bucket. Queries change from
  `histogram_quantile(0.9, rate(x_bucket[5m]))` to `histogram_quantile(0.9, rate(x[5m]))`.
- `convert_classic_histograms_to_nhcb: true` stores classic histograms as native histograms with
  custom buckets; `always_scrape_classic_histograms: true` keeps the `_bucket` series during a migration.

## Recording rules

Recording rules cut query cost; they do not reduce ingestion. Record the aggregate
(`job:http_requests:rate5m`), move dashboards to it, then drop the raw label.

## Churn

Churn comes from identities that rotate: pods, containers, batch runs, rollouts. The head keeps
every series seen in the last few hours, so churn costs memory even when the live set is small.
Drop per-run labels (`run_id`, `container_id`, `pod_uid`), aggregate per job, and use
`sum_over_time(scrape_series_added[1h])` by job to find the source.
