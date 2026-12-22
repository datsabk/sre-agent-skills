## PromQL cardinality audit

Context: `n/a` · Scope: Prometheus API (saved capture) · Generated: 2026-01-01T12:00:00Z · Replay of a saved capture

**5 problem(s) found.**

| # | Severity | Object | Finding |
|---|---|---|---|
| 1 | high | job/payments-api | Job `payments-api` produces 90% of all scraped samples |
| 2 | high | label/path | Label `path` holds URL paths with IDs (12500 values): an unbounded identifier |
| 3 | high | label/user_id | Label `user_id` holds UUIDs (48000 values): an unbounded identifier |
| 4 | high | metric/http_request_duration_seconds_bucket | Histogram `http_request_duration_seconds` has 620000 bucket series (49% of head series) |
| 5 | medium | metric/http_requests_total | `http_requests_total` has 95000 series (7% of head series) |

### 1. Job `payments-api` produces 90% of all scraped samples

- **Severity:** high
- **Object:** `job/payments-api`
- **Finding id:** `cardinality.job_dominates`

Evidence:

- `payments-api`: 1050000 samples per scrape after metric relabeling, 90% of 1155100 across all jobs.
- Largest single target of the job exposes 360000 samples per scrape.
- Next jobs: node 62000, kube-state-metrics 41000, prometheus 2100.
- Top metrics from this job: http_request_duration_seconds_bucket, http_requests_total, http_request_duration_seconds_count, http_request_duration_seconds_sum.

Next steps (read-only unless marked HUMAN-RUN):

- If this Prometheus is dedicated to `payments-api`, this is expected; otherwise one exporter can starve the others.
- Per-target volume: topk(10, scrape_samples_post_metric_relabeling{job="payments-api"}); what is new: topk(10, scrape_series_added{job="payments-api"}).
- Proposed (HUMAN-RUN): set `sample_limit: 541000` on scrape job `payments-api` (about 1.5x its largest target today). Blast radius: a target that exceeds the limit fails its whole scrape (`up` = 0, no samples kept), which also fires `up`-based alerts for the job. Rollback: remove `sample_limit` and reload.
- Proposed (HUMAN-RUN): drop the job's heaviest unused metrics with `metric_relabel_configs` (`action: drop` on `__name__`). Blast radius: rules and dashboards that read them; dashboards and other consumers (federation, remote-write readers) are not visible to this script; search them too. Rollback: remove the rule, run `promtool check config`, and reload Prometheus; data dropped in between is not recoverable.

### 2. Label `path` holds URL paths with IDs (12500 values): an unbounded identifier

- **Severity:** high
- **Object:** `label/path`
- **Finding id:** `cardinality.unbounded_label_values`

Evidence:

- `path` has 12500 distinct values in the head block.
- Sample of 5 values: 100% look like URL paths with IDs, e.g. `/api/v1/orders/100231`, `/api/v1/orders/100232`, `/api/v1/orders/100245/items`.
- Label values use 597Ki of index memory (48 bytes per value on average).
- Carried by: http_request_duration_seconds_bucket, http_requests_total (job payments-api).

Next steps (read-only unless marked HUMAN-RUN):

- Find the metrics that carry it: topk(10, count by (__name__, job) ({path!=""})) (touches every series with the label; run it off-peak).
- Proposed (HUMAN-RUN): stop putting URL paths with IDs in metric labels at the source (use logs, traces or exemplars); meanwhile drop the label in scrape job `payments-api`: `metric_relabel_configs: [{action: labeldrop, regex: path}]`. Blast radius: every metric of the job loses `path`; series that differed only by it collide and Prometheus keeps one of them, so drop or aggregate those metrics instead; no loaded alerting or recording rule mentions `path`; dashboards and other consumers (federation, remote-write readers) are not visible to this script; search them too. Rollback: remove the rule, run `promtool check config`, and reload Prometheus; data dropped in between is not recoverable.
- Proposed (HUMAN-RUN): guard the job with `label_limit` and `sample_limit` so the next explosion fails one scrape instead of the server. Blast radius: a target over a limit fails its whole scrape (`up` = 0). Rollback: remove the limits and reload.

### 3. Label `user_id` holds UUIDs (48000 values): an unbounded identifier

- **Severity:** high
- **Object:** `label/user_id`
- **Finding id:** `cardinality.unbounded_label_values`

Evidence:

- `user_id` has 48000 distinct values in the head block.
- Sample of 5 values: 100% look like UUIDs, e.g. `0007c1a2-5b3e-4c1d-9f2e-1a2b3c4d5e6f`, `000a9e4f-77d2-4f8a-b1c3-9d8e7f6a5b4c`, `0011b6d0-2c4f-4e9a-8b7d-6c5e4f3a2b1c`.
- Label values use 1Mi of index memory (36 bytes per value on average).
- Carried by: http_request_duration_seconds_bucket, http_requests_total (job payments-api).

Next steps (read-only unless marked HUMAN-RUN):

- Find the metrics that carry it: topk(10, count by (__name__, job) ({user_id!=""})) (touches every series with the label; run it off-peak).
- Proposed (HUMAN-RUN): stop putting UUIDs in metric labels at the source (use logs, traces or exemplars); meanwhile drop the label in scrape job `payments-api`: `metric_relabel_configs: [{action: labeldrop, regex: user_id}]`. Blast radius: every metric of the job loses `user_id`; series that differed only by it collide and Prometheus keeps one of them, so drop or aggregate those metrics instead; 1 loaded rule(s) mention `user_id`: record `user:http_requests:rate5m` (group payments); dashboards and other consumers (federation, remote-write readers) are not visible to this script; search them too. Rollback: remove the rule, run `promtool check config`, and reload Prometheus; data dropped in between is not recoverable.
- Proposed (HUMAN-RUN): guard the job with `label_limit` and `sample_limit` so the next explosion fails one scrape instead of the server. Blast radius: a target over a limit fails its whole scrape (`up` = 0). Rollback: remove the limits and reload.

### 4. Histogram `http_request_duration_seconds` has 620000 bucket series (49% of head series)

- **Severity:** high
- **Object:** `metric/http_request_duration_seconds_bucket`
- **Finding id:** `cardinality.histogram_bucket_explosion`

Evidence:

- `http_request_duration_seconds_bucket`: 620000 series of 1250000 in the head (49%).
- About 20 buckets (`le` values) x 31000 label combinations (from 31000 `http_request_duration_seconds_count` series).
- Exposed by job(s): payments-api (from a sample of 2 series).
- Labels on this histogram that are themselves flagged: path, user_id.

Next steps (read-only unless marked HUMAN-RUN):

- Count the buckets: count(count by (le) ({__name__="http_request_duration_seconds_bucket"})); find the heaviest jobs: topk(10, count by (job) ({__name__="http_request_duration_seconds_bucket"})).
- Proposed (HUMAN-RUN): remove high-cardinality labels from the histogram at the source, or in scrape job `payments-api` drop them for this metric only: `metric_relabel_configs: [{source_labels: [__name__], regex: 'http_request_duration_seconds_bucket', target_label: <label>, replacement: '', action: replace}]`. Blast radius: series that differed only by that label collide and Prometheus keeps one of them, so aggregate first or drop the whole series; 1 loaded rule(s) mention `http_request_duration_seconds_bucket`: alert `PaymentsHighLatency` (group payments); dashboards and other consumers (federation, remote-write readers) are not visible to this script; search them too. Rollback: remove the rule, run `promtool check config`, and reload Prometheus; data dropped in between is not recoverable.
- Proposed (HUMAN-RUN): fewer buckets: drop unneeded boundaries with `{source_labels: [__name__, le], regex: 'http_request_duration_seconds_bucket;(<le1>|<le2>)', action: drop}` (keep `+Inf`), or store the histogram natively: `convert_classic_histograms_to_nhcb: true` (Prometheus 3) or native histograms with `scrape_native_histograms: true` (stable since 3.8). Blast radius: quantiles get coarser (dropped buckets), or queries on `http_request_duration_seconds_bucket` stop matching and must use `histogram_quantile(0.9, rate(http_request_duration_seconds[5m]))` (native). Rollback: revert the scrape config and reload.
- Proposed (HUMAN-RUN): if dashboards only need per-job latency, record `job:http_request_duration_seconds_bucket:rate5m` = `sum by (job, le) (rate(http_request_duration_seconds_bucket[5m]))` and query that; this cuts query cost, not ingestion. Blast radius: one new series per job and bucket. Rollback: delete the rule and reload.

### 5. `http_requests_total` has 95000 series (7% of head series)

- **Severity:** medium
- **Object:** `metric/http_requests_total`
- **Finding id:** `cardinality.high_series_metric`

Evidence:

- `http_requests_total`: 95000 series of 1250000 in the head (7%).
- Exposed by job(s): payments-api (from a sample of 1 series).
- Labels on this metric that are themselves flagged: path, user_id.

Next steps (read-only unless marked HUMAN-RUN):

- Break it down by label: re-run this script with --metric http_requests_total; heaviest jobs: topk(10, count by (job) ({__name__="http_requests_total"})).
- Proposed (HUMAN-RUN): in scrape job `payments-api`, remove `path` from this metric only: `metric_relabel_configs: [{source_labels: [__name__], regex: 'http_requests_total', target_label: path, replacement: '', action: replace}]` (better: stop emitting it in the instrumentation). Blast radius: series that differed only by `path` collide and Prometheus keeps one of them; no loaded alerting or recording rule mentions `path`; dashboards and other consumers (federation, remote-write readers) are not visible to this script; search them too. Rollback: remove the rule, run `promtool check config`, and reload Prometheus; data dropped in between is not recoverable.
- Proposed (HUMAN-RUN): if dashboards only need an aggregate, record it (`job:http_requests:rate5m` = `sum by (job) (rate(http_requests_total[5m]))`) and query that; this cuts query cost, not ingestion. Blast radius: one new series per job. Rollback: delete the rule and reload.

### Notes

- Server: Prometheus 3.17.0; up 3d4h; retention 15d.
- Head block: 1250000 series, 3400000 label pairs (from /api/v1/status/tsdb, top 20 per statistic).
- Top metrics by series: http_request_duration_seconds_bucket 620000 (49%), http_requests_total 95000 (7%), http_request_duration_seconds_count 31000 (2%), http_request_duration_seconds_sum 31000 (2%), node_cpu_seconds_total 9600 (0%), kube_pod_container_status_restarts_total 4100 (0%).
- Labels with the most values: user_id 48000, path 12500, __name__ 2400, instance 700, pod 640, le 21, method 5.
- Samples per scrape by job: payments-api 1050000 (90%), node 62000 (5%), kube-state-metrics 41000 (3%), prometheus 2100 (0%).
- Label values were sampled with limit=200 and series with limit=20-30; samples show value shapes and which metrics and jobs carry a label.
- Every proposal is a config change for a human to review, test with `promtool check config`, and roll out; nothing was changed.
