## PromQL cardinality audit

Context: `n/a` · Scope: Prometheus API (saved capture) · Generated: 2026-01-01T12:00:00Z · Replay of a saved capture

**6 problem(s) found.**

| # | Severity | Object | Finding |
|---|---|---|---|
| 1 | high | label/container_id | Label `container_id` holds long hex IDs (15000 values): an unbounded identifier |
| 2 | high | metric/batch_task_duration_seconds | `batch_task_duration_seconds` has 180000 series (20% of head series) |
| 3 | high | server/head | High series churn: 432000 new series per hour against 900000 head series |
| 4 | medium | label/run_id | Label `run_id` holds numeric IDs (9200 values): an unbounded identifier |
| 5 | medium | metric/container_cpu_usage_seconds_total | `container_cpu_usage_seconds_total` has 96000 series (10% of head series) |
| 6 | medium | metric/container_memory_working_set_bytes | `container_memory_working_set_bytes` has 96000 series (10% of head series) |

### 1. Label `container_id` holds long hex IDs (15000 values): an unbounded identifier

- **Severity:** high
- **Object:** `label/container_id`
- **Finding id:** `cardinality.unbounded_label_values`

Evidence:

- `container_id` has 15000 distinct values in the head block.
- Sample of 3 values: 100% look like long hex IDs, e.g. `0a1f4c9e8b7d6c5a4f3e2d1c0b9a8f7e6d5c4b3a2f1e0d9c8b7a6f5e4...`, `0a2e5d8c7b6a5f4e3d2c1b0a9f8e7d6c5b4a3f2e1d0c9b8a7f6e5d4c3...`, `0a3d6c9b8a7f6e5d4c3b2a1f0e9d8c7b6a5f4e3d2c1b0a9f8e7d6c5b4...`.
- Label values use 1Mi of index memory (72 bytes per value on average).
- Carried by: container_cpu_usage_seconds_total (job kubelet).

Next steps (read-only unless marked HUMAN-RUN):

- Find the metrics that carry it: topk(10, count by (__name__, job) ({container_id!=""})) (touches every series with the label; run it off-peak).
- Proposed (HUMAN-RUN): stop putting long hex IDs in metric labels at the source (use logs, traces or exemplars); meanwhile drop the label in scrape job `kubelet`: `metric_relabel_configs: [{action: labeldrop, regex: container_id}]`. Blast radius: every metric of the job loses `container_id`; series that differed only by it collide and Prometheus keeps one of them, so drop or aggregate those metrics instead; no loaded alerting or recording rule mentions `container_id`; dashboards and other consumers (federation, remote-write readers) are not visible to this script; search them too. Rollback: remove the rule, run `promtool check config`, and reload Prometheus; data dropped in between is not recoverable.
- Proposed (HUMAN-RUN): guard the job with `label_limit` and `sample_limit` so the next explosion fails one scrape instead of the server. Blast radius: a target over a limit fails its whole scrape (`up` = 0). Rollback: remove the limits and reload.

### 2. `batch_task_duration_seconds` has 180000 series (20% of head series)

- **Severity:** high
- **Object:** `metric/batch_task_duration_seconds`
- **Finding id:** `cardinality.high_series_metric`

Evidence:

- `batch_task_duration_seconds`: 180000 series of 900000 in the head (20%).
- Exposed by job(s): batch-runner (from a sample of 1 series).
- Labels on this metric that are themselves flagged: run_id.

Next steps (read-only unless marked HUMAN-RUN):

- Break it down by label: re-run this script with --metric batch_task_duration_seconds; heaviest jobs: topk(10, count by (job) ({__name__="batch_task_duration_seconds"})).
- Proposed (HUMAN-RUN): in scrape job `batch-runner`, remove `run_id` from this metric only: `metric_relabel_configs: [{source_labels: [__name__], regex: 'batch_task_duration_seconds', target_label: run_id, replacement: '', action: replace}]` (better: stop emitting it in the instrumentation). Blast radius: series that differed only by `run_id` collide and Prometheus keeps one of them; no loaded alerting or recording rule mentions `run_id`; dashboards and other consumers (federation, remote-write readers) are not visible to this script; search them too. Rollback: remove the rule, run `promtool check config`, and reload Prometheus; data dropped in between is not recoverable.
- Proposed (HUMAN-RUN): if dashboards only need an aggregate, record it (`job:batch_task_duration_seconds:sum` = `sum by (job) (batch_task_duration_seconds)`) and query that; this cuts query cost, not ingestion. Blast radius: one new series per job. Rollback: delete the rule and reload.

### 3. High series churn: 432000 new series per hour against 900000 head series

- **Severity:** high
- **Object:** `server/head`
- **Finding id:** `cardinality.high_churn`

Evidence:

- rate(prometheus_tsdb_head_series_created_total[1h]) = 120/s, about 432000 series per hour (48% of the 900000 head series).
- Targets expose 310000 samples per scrape, so about 65% of head series are no longer scraped (churned or stale; they stay in memory until head compaction).
- New series in the last hour by job: batch-runner 380000, kubelet 41000, kube-state-metrics 9000.
- Head series split across values of `run_id`: run_id=88121 (1200), run_id=88122 (1200), run_id=88123 (1180).
- Labels that change when pods or runs are replaced: pod (15000 values), container_id (15000 values), run_id (9200 values), instance (410 values).

Next steps (read-only unless marked HUMAN-RUN):

- Confirm which job churns: topk(10, sum by (job) (sum_over_time(scrape_series_added[1h]))); compare rate(prometheus_tsdb_head_series_created_total[5m]) with rate(prometheus_tsdb_head_series_removed_total[5m]) over a day.
- Short-lived pods, batch runs and frequent rollouts each create a fresh set of series; per-run identifiers (run or build IDs, pod UIDs, container IDs) do the same on every restart.
- Proposed (HUMAN-RUN): in scrape job `batch-runner`, drop per-instance identifiers that no query needs, e.g. `metric_relabel_configs: [{action: labeldrop, regex: 'run_id'}]`. Blast radius: series that differed only by those labels collide and Prometheus keeps one of them; no loaded alerting or recording rule mentions `run_id`; dashboards and other consumers (federation, remote-write readers) are not visible to this script; search them too. Rollback: remove the rule, run `promtool check config`, and reload Prometheus; data dropped in between is not recoverable.
- For batch work, publish one result per job (for example via recording rules or a final summary metric) instead of a label per run.

### 4. Label `run_id` holds numeric IDs (9200 values): an unbounded identifier

- **Severity:** medium
- **Object:** `label/run_id`
- **Finding id:** `cardinality.unbounded_label_values`

Evidence:

- `run_id` has 9200 distinct values in the head block.
- Sample of 6 values: 100% look like numeric IDs, e.g. `80001`, `80002`, `80003`.
- Label values use 53Ki of index memory (6 bytes per value on average).
- Carried by: batch_task_duration_seconds (job batch-runner).

Next steps (read-only unless marked HUMAN-RUN):

- Find the metrics that carry it: topk(10, count by (__name__, job) ({run_id!=""})) (touches every series with the label; run it off-peak).
- Proposed (HUMAN-RUN): stop putting numeric IDs in metric labels at the source (use logs, traces or exemplars); meanwhile drop the label in scrape job `batch-runner`: `metric_relabel_configs: [{action: labeldrop, regex: run_id}]`. Blast radius: every metric of the job loses `run_id`; series that differed only by it collide and Prometheus keeps one of them, so drop or aggregate those metrics instead; no loaded alerting or recording rule mentions `run_id`; dashboards and other consumers (federation, remote-write readers) are not visible to this script; search them too. Rollback: remove the rule, run `promtool check config`, and reload Prometheus; data dropped in between is not recoverable.
- Proposed (HUMAN-RUN): guard the job with `label_limit` and `sample_limit` so the next explosion fails one scrape instead of the server. Blast radius: a target over a limit fails its whole scrape (`up` = 0). Rollback: remove the limits and reload.

### 5. `container_cpu_usage_seconds_total` has 96000 series (10% of head series)

- **Severity:** medium
- **Object:** `metric/container_cpu_usage_seconds_total`
- **Finding id:** `cardinality.high_series_metric`

Evidence:

- `container_cpu_usage_seconds_total`: 96000 series of 900000 in the head (10%).
- Exposed by job(s): kubelet (from a sample of 1 series).
- Labels on this metric that are themselves flagged: container_id.

Next steps (read-only unless marked HUMAN-RUN):

- Break it down by label: re-run this script with --metric container_cpu_usage_seconds_total; heaviest jobs: topk(10, count by (job) ({__name__="container_cpu_usage_seconds_total"})).
- Proposed (HUMAN-RUN): in scrape job `kubelet`, remove `container_id` from this metric only: `metric_relabel_configs: [{source_labels: [__name__], regex: 'container_cpu_usage_seconds_total', target_label: container_id, replacement: '', action: replace}]` (better: stop emitting it in the instrumentation). Blast radius: series that differed only by `container_id` collide and Prometheus keeps one of them; no loaded alerting or recording rule mentions `container_id`; dashboards and other consumers (federation, remote-write readers) are not visible to this script; search them too. Rollback: remove the rule, run `promtool check config`, and reload Prometheus; data dropped in between is not recoverable.
- Proposed (HUMAN-RUN): if dashboards only need an aggregate, record it (`job:container_cpu_usage_seconds:rate5m` = `sum by (job) (rate(container_cpu_usage_seconds_total[5m]))`) and query that; this cuts query cost, not ingestion. Blast radius: one new series per job. Rollback: delete the rule and reload.

### 6. `container_memory_working_set_bytes` has 96000 series (10% of head series)

- **Severity:** medium
- **Object:** `metric/container_memory_working_set_bytes`
- **Finding id:** `cardinality.high_series_metric`

Evidence:

- `container_memory_working_set_bytes`: 96000 series of 900000 in the head (10%).

Next steps (read-only unless marked HUMAN-RUN):

- Break it down by label: re-run this script with --metric container_memory_working_set_bytes; heaviest jobs: topk(10, count by (job) ({__name__="container_memory_working_set_bytes"})).
- Proposed (HUMAN-RUN): if nothing needs it, drop the metric in the scrape job that exposes it: `metric_relabel_configs: [{source_labels: [__name__], regex: 'container_memory_working_set_bytes', action: drop}]`. Blast radius: no loaded alerting or recording rule mentions `container_memory_working_set_bytes`; dashboards and other consumers (federation, remote-write readers) are not visible to this script; search them too. Rollback: remove the rule, run `promtool check config`, and reload Prometheus; data dropped in between is not recoverable.
- Proposed (HUMAN-RUN): if dashboards only need an aggregate, record it (`job:container_memory_working_set_bytes:sum` = `sum by (job) (container_memory_working_set_bytes)`) and query that; this cuts query cost, not ingestion. Blast radius: one new series per job. Rollback: delete the rule and reload.

### Notes

- Server: Prometheus 3.17.0; up 5d6h; retention 15d.
- Head block: 900000 series, 2100000 label pairs (from /api/v1/status/tsdb, top 20 per statistic).
- Top metrics by series: batch_task_duration_seconds 180000 (20%), container_cpu_usage_seconds_total 96000 (10%), container_memory_working_set_bytes 96000 (10%), kube_pod_info 15000 (1%), batch_task_records_total 14000 (1%).
- Labels with the most values: pod 15000, container_id 15000, run_id 9200, __name__ 1800, instance 410, le 21.
- Samples per scrape by job: kubelet 150000 (48%), batch-runner 96000 (30%), kube-state-metrics 52000 (16%), node 12000 (3%).
- Label values were sampled with limit=200 and series with limit=20-30; samples show value shapes and which metrics and jobs carry a label.
- Every proposal is a config change for a human to review, test with `promtool check config`, and roll out; nothing was changed.
