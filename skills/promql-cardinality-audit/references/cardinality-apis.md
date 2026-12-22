# Cardinality APIs and version notes

Verified against `docs/querying/api.md`, `web/api/v1/api.go` and `CHANGELOG.md` in
prometheus/prometheus (v3.17), and the Thanos, Mimir and VictoriaMetrics docs.

## What the script calls (GET only)

| Endpoint | Used for | Version notes |
|---|---|---|
| `/api/v1/status/tsdb?limit=N` | `headStats` (`numSeries`, `numLabelPairs`), `seriesCountByMetricName`, `labelValueCountByLabelName`, `memoryInBytesByLabelName`, `seriesCountByLabelValuePair` | `limit` since 2.45 (older servers ignore it and return 10 items); at most 10000 since 3.9 (larger values return HTTP 400) |
| `/api/v1/status/buildinfo`, `/api/v1/status/runtimeinfo` | Version (decides whether `limit` is honored), uptime (`startTime`, `serverTime`), `storageRetention` | Since 2.14 |
| `/api/v1/query?query=...` | The churn and scrape-volume queries below | `limit` on queries exists only since 3.2, so results are bounded with `topk` |
| `/api/v1/label/<name>/values?limit=200` | A sample of values for shape detection; values come back sorted and truncation adds the warning `results truncated due to limit` | `limit` since 2.51, `match[]` since 2.24; UTF-8 label names use the `U__` escaping in the path |
| `/api/v1/series?match[]=...&limit=20` | Which metrics and jobs carry a label (matched on single sampled values, so the lookup stays cheap) | `limit` since 2.51; the server stops reading after `limit` series |
| `/api/v1/labels?match[]=<metric>` | Label names of one metric (`--metric`) | `match[]` since 2.24 |
| `/api/v1/rules?exclude_alerts=true` | Blast radius: loaded rules that mention a metric or label | `exclude_alerts` since 2.49; older servers ignore it |

On servers that do not report Prometheus 2.51 or later, the script samples only labels whose
value count is already known to be at most 2000 and takes no series samples, because those
servers ignore `limit` and could return millions of values.

Queries:

- `rate(prometheus_tsdb_head_series_created_total[1h])`: series created per second (the server must scrape itself).
- `topk(20, sum by (job) (scrape_samples_post_metric_relabeling))`, the same with `max by (job)`, and `sum(...)`: samples per scrape by job, the largest target, and the total.
- `topk(10, sum by (job) (sum_over_time(scrape_series_added[1h])))`: new series per job in the last hour.
- `count by (__name__) ({__name__=~"<histogram>_count|..."})`: label combinations per histogram, so buckets = `_bucket` series / `_count` series.

## Thresholds

| Check | Medium | High |
|---|---|---|
| Series of one metric | 20000, or 10% of head and 5000 | 100000, or 25% of head and 10000 |
| ID-shaped label (UUID, hex, IP, email, URL, path with IDs, timestamp, long text) | 100 values | 1000 values |
| Numeric-ID label | 1000 values | 10000 values |
| Any label | 10000 values | |
| Series created per hour / head series | 10% | 25% (on a server up less than 1 hour, only when 30% of the head is no longer scraped) |
| One job's share of scraped samples | 50% and 10000 samples | 50% and 100000 samples |

A label is ID-shaped when at least half of the sampled values match one shape. Target-identity
labels (`instance`, `pod`, `node`, `job`, `namespace`, `container`, `le`, `quantile`) are not judged
by count; they appear in the churn evidence instead.

## Other backends

| Backend | `/api/v1/status/tsdb` | Use instead |
|---|---|---|
| Thanos Query | v0.40.0 and later | Older: Thanos Receive (since v0.27.0, `THANOS-TENANT` header per tenant) or each Prometheus behind a sidecar |
| Grafana Mimir | Not served | `<prefix>/api/v1/cardinality/label_names?limit=20`, `<prefix>/api/v1/cardinality/label_values?label_names[]=<label>`, `<prefix>/api/v1/cardinality/active_series?selector=<selector>`; enable with `-querier.cardinality-analysis-enabled`; multi-tenant setups need the tenant header, which the script cannot send |
| VictoriaMetrics | Served with `topN`, `date`, `focusLabel` and `match[]`; returns `totalSeries` instead of `headStats` (normalized by the script) | The cardinality explorer in vmui; cluster vmselect paths look like `/select/<tenant>/prometheus`. Its buildinfo reports version 2.24.0, so label sampling stays bounded |

## Limits of the analysis

- `/api/v1/status/tsdb` covers the head block (roughly the last 2-3 hours), not the full retention.
- Top-N lists hide the long tail; raise `--top` (at most 10000) for a wider view.
- Shapes come from a sorted sample; a label with mixed shapes may be misjudged.
- Rule usage is a word match on rule text; dashboards, federation and remote-write consumers are invisible.
