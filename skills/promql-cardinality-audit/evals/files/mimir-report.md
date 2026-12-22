## PromQL cardinality audit

Context: `n/a` · Scope: Prometheus API (saved capture) · Generated: 2026-01-01T12:00:00Z · Replay of a saved capture

**1 problem(s) found.**

| # | Severity | Object | Finding |
|---|---|---|---|
| 1 | medium | endpoint/api/v1/status/tsdb | Cardinality statistics are unavailable: GET /api/v1/status/tsdb failed |

### 1. Cardinality statistics are unavailable: GET /api/v1/status/tsdb failed

- **Severity:** medium
- **Object:** `endpoint/api/v1/status/tsdb`
- **Finding id:** `cardinality.tsdb_status_unavailable`

Evidence:

- Server: Grafana Mimir 2.17.0
- Without /api/v1/status/tsdb there are no series counts by metric or label; only the query-based checks ran (see Data gaps for the HTTP error).
- Grafana Mimir does not serve /api/v1/status/tsdb; it has its own cardinality API.

Next steps (read-only unless marked HUMAN-RUN):

- Grafana Mimir: GET <prefix>/api/v1/cardinality/label_names?limit=20 and GET <prefix>/api/v1/cardinality/label_values?label_names[]=<label>&limit=20 (they need -querier.cardinality-analysis-enabled and the tenant header your gateway adds); GET <prefix>/api/v1/cardinality/active_series?selector=<selector> lists active series.
- Read-only fallback on any Prometheus-compatible API: topk(20, count by (__name__) ({__name__=~".+"})) is accurate but expensive; run it off-peak.

### Notes

- Server: Grafana Mimir 2.17.0.
- Churn unknown: rate(prometheus_tsdb_head_series_created_total[1h]) returned no data (the server does not scrape its own metrics, or is not Prometheus).
- Every proposal is a config change for a human to review, test with `promtool check config`, and roll out; nothing was changed.

### Data gaps

- runtimeinfo: GET http://mimir.example.com/prometheus/api/v1/status/runtimeinfo failed: curl: (22) The requested URL returned error: 404
- tsdb: GET http://mimir.example.com/prometheus/api/v1/status/tsdb?limit=20&topN=20 failed: curl: (22) The requested URL returned error: 404
