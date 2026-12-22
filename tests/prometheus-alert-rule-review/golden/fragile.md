## Prometheus alert rule review

Context: `n/a` · Scope: rule files fragile.yaml · Generated: 2026-01-01T12:00:00Z · Replay of a saved capture

**17 problem(s) found.**

| # | Severity | Object | Finding |
|---|---|---|---|
| 1 | high | fragile.yaml group/payments alert/PaymentsInstanceErrors | rate() uses a [30s] window, shorter than 4x the 30s scrape interval |
| 2 | high | fragile.yaml group/payments alert/PaymentsLatencyHigh | histogram_quantile() over classic buckets, but `sum` drops the `le` label |
| 3 | high | fragile.yaml group/payments alert/PaymentsTargetDown | `up == 0` alert without `for:` pages on a single failed scrape |
| 4 | medium | alert/PaymentsLatencyHigh | Alert `PaymentsLatencyHigh` is defined 2 times with the same labels |
| 5 | medium | fragile.yaml group/payments | 1 alert(s) have no `severity` label |
| 6 | medium | fragile.yaml group/payments alert/PaymentsErrorsHigh | Counter `http_requests_total` is used without rate() or increase() |
| 7 | medium | fragile.yaml group/payments alert/PaymentsErrorsHigh | Alert has no `for:`, so it fires on the first evaluation that matches |
| 8 | medium | fragile.yaml group/payments alert/PaymentsInstanceErrors | Templates use $labels.instance, but the expression's aggregation removes it |
| 9 | medium | fragile.yaml group/payments alert/PaymentsReplicasChanging | increase() is applied to `kube_deployment_status_replicas`, which does not look like a counter |
| 10 | low | all inputs | No alert uses absent() or absent_over_time() |
| 11 | low | all inputs | No always-firing heartbeat alert (dead man's switch) |
| 12 | low | fragile.yaml | promtool reports lint problems |
| 13 | low | fragile.yaml group/payments | 6 alert(s) lack summary, description or runbook_url |
| 14 | low | fragile.yaml group/payments | 1 recording rule(s) do not follow level:metric:operations |
| 15 | low | fragile.yaml group/payments alert/PaymentsReplicasChanging | Matcher `namespace=~".*"` matches everything and filters nothing |
| 16 | low | fragile.yaml group/payments alert/PaymentsSpikyTraffic | Alert uses irate(), which only looks at the last two samples |
| 17 | low | fragile.yaml group/payments-tiers | 1 alert(s) lack summary, description or runbook_url |

### 1. rate() uses a [30s] window, shorter than 4x the 30s scrape interval

- **Severity:** high
- **Object:** `fragile.yaml group/payments alert/PaymentsInstanceErrors`
- **Finding id:** `rules.short_range_window`

Evidence:

- expr: sum by (job) (rate(http_requests_total{job="payments-api", code=~"5.."}[30s])) > 1
- [30s] holds at most 1 samples at a 30s scrape interval; one missed or late scrape leaves rate() with too few points and the result disappears.

Next steps (read-only unless marked HUMAN-RUN):

- Use at least [2m] (4x the scrape interval, the same rule Grafana's $__rate_interval follows); check the real interval of the job (--scrape-interval).
- Proposed (HUMAN-RUN): widen the window in source control, run `promtool check rules`, and reload. Blast radius: this rule reacts a little slower. Rollback: revert the rule file and reload.

### 2. histogram_quantile() over classic buckets, but `sum` drops the `le` label

- **Severity:** high
- **Object:** `fragile.yaml group/payments alert/PaymentsLatencyHigh`
- **Finding id:** `rules.histogram_quantile_without_le`

Evidence:

- expr: histogram_quantile(0.99, sum by (job) (rate(http_request_duration_seconds_bucket{job="payments-api"}[5m]))) > 0.5
- sum by (job) removes `le`, so histogram_quantile() gets no buckets and returns nothing.

Next steps (read-only unless marked HUMAN-RUN):

- Keep `le` in the aggregation: `sum by (job, le) (rate(http_request_duration_seconds_bucket[5m]))`.
- Proposed (HUMAN-RUN): fix the rule in source control, run `promtool check rules`, and reload. Blast radius: this rule only; it starts returning values. Rollback: revert the rule file and reload.

### 3. `up == 0` alert without `for:` pages on a single failed scrape

- **Severity:** high
- **Object:** `fragile.yaml group/payments alert/PaymentsTargetDown`
- **Finding id:** `rules.up_without_for`

Evidence:

- expr: up{job="payments-api"} == 0
- for: not set; one timed-out scrape (a deploy, a GC pause, a network blip) fires it.

Next steps (read-only unless marked HUMAN-RUN):

- Add `for: 5m` (at least a few scrape intervals); consider absent() or a staleness check for targets that disappear.
- Proposed (HUMAN-RUN): add `for:` in source control, run `promtool check rules`, and reload. Blast radius: the alert fires a few minutes later. Rollback: revert the rule file and reload.

### 4. Alert `PaymentsLatencyHigh` is defined 2 times with the same labels

- **Severity:** medium
- **Object:** `alert/PaymentsLatencyHigh`
- **Finding id:** `rules.duplicate_alert_name`

Evidence:

- Defined in: fragile.yaml group/payments; fragile.yaml group/payments-tiers.

Next steps (read-only unless marked HUMAN-RUN):

- Same-name alerts are fine as severity tiers with different labels; identical ones fire twice or hide each other in Alertmanager. Remove one or give each a distinct severity.

### 5. 1 alert(s) have no `severity` label

- **Severity:** medium
- **Object:** `fragile.yaml group/payments`
- **Finding id:** `rules.missing_severity`

Evidence:

- Alerts without severity: PaymentsReplicasChanging.

Next steps (read-only unless marked HUMAN-RUN):

- Add a `severity` label (for example page, ticket or info) so Alertmanager can route them; unrouted alerts land on the default receiver.
- Proposed (HUMAN-RUN): add the labels in source control and reload. Blast radius: routing of these alerts changes. Rollback: revert and reload.

### 6. Counter `http_requests_total` is used without rate() or increase()

- **Severity:** medium
- **Object:** `fragile.yaml group/payments alert/PaymentsErrorsHigh`
- **Finding id:** `rules.counter_without_rate`

Evidence:

- expr: http_requests_total{job="payments-api", code=~"5.."} > 100
- `http_requests_total` is used without rate() or increase(), so the value is a running total that resets when the process restarts.

Next steps (read-only unless marked HUMAN-RUN):

- Wrap each counter in rate() or increase() over at least 2m, then aggregate: `sum by (job) (rate(http_requests_total[5m]))`.
- Proposed (HUMAN-RUN): change the rule in source control, run `promtool check rules`, and reload. Blast radius: this rule only (and anything that reads its output). Rollback: revert the rule file and reload.

### 7. Alert has no `for:`, so it fires on the first evaluation that matches

- **Severity:** medium
- **Object:** `fragile.yaml group/payments alert/PaymentsErrorsHigh`
- **Finding id:** `rules.missing_for`

Evidence:

- expr: http_requests_total{job="payments-api", code=~"5.."} > 100
- for: not set

Next steps (read-only unless marked HUMAN-RUN):

- Add a `for:` that covers normal blips (often 5m-15m; at least 2-3 evaluation intervals).
- Proposed (HUMAN-RUN): add `for:` in source control, run `promtool check rules`, and reload. Blast radius: the alert fires later. Rollback: revert the rule file and reload.

### 8. Templates use $labels.instance, but the expression's aggregation removes it

- **Severity:** medium
- **Object:** `fragile.yaml group/payments alert/PaymentsInstanceErrors`
- **Finding id:** `rules.label_removed_by_aggregation`

Evidence:

- expr: sum by (job) (rate(http_requests_total{job="payments-api", code=~"5.."}[30s])) > 1
- Labels left after the aggregation: job.
- `$labels` holds only the expression's output labels (not the rule's own `labels:`), so these render as empty strings.

Next steps (read-only unless marked HUMAN-RUN):

- Add `instance` to the by () clause, or stop using it in the annotations.
- Proposed (HUMAN-RUN): fix the rule in source control, run `promtool check rules`, and reload. Blast radius: adding a by label can split one alert into several. Rollback: revert the rule file and reload.

### 9. increase() is applied to `kube_deployment_status_replicas`, which does not look like a counter

- **Severity:** medium
- **Object:** `fragile.yaml group/payments alert/PaymentsReplicasChanging`
- **Finding id:** `rules.rate_on_gauge`

Evidence:

- expr: increase(kube_deployment_status_replicas{namespace=~".*", deployment="payments-api"}[10m]) > 3
- `kube_deployment_status_replicas` does not end in _total, _count, _sum or _bucket and is named like a gauge.
- rate(), irate(), increase() and resets() are only meaningful for counters; on a gauge every decrease is treated as a counter reset.

Next steps (read-only unless marked HUMAN-RUN):

- For gauges use deriv() or delta() for change, or avg_over_time()/max_over_time() for level; if `kube_deployment_status_replicas` is a native histogram, ignore this.
- Proposed (HUMAN-RUN): change the rule in source control, run `promtool check rules`, and reload. Blast radius: this rule only. Rollback: revert the rule file and reload.

### 10. No alert uses absent() or absent_over_time()

- **Severity:** low
- **Object:** `all inputs`
- **Finding id:** `rules.no_absent_alerts`

Evidence:

- When a target disappears from service discovery, its series vanish and threshold alerts on them stay silent.

Next steps (read-only unless marked HUMAN-RUN):

- Add absent() alerts for the metrics you cannot afford to lose, for example `absent(up{job="payments-api"})` with `for: 10m`.

### 11. No always-firing heartbeat alert (dead man's switch)

- **Severity:** low
- **Object:** `all inputs`
- **Finding id:** `rules.no_deadman_switch`

Evidence:

- None of the 7 alerts is `vector(1)`; if Prometheus, rule evaluation or Alertmanager stops, nothing notices.

Next steps (read-only unless marked HUMAN-RUN):

- If the heartbeat lives in another rule file, ignore this; otherwise add an always-firing `Watchdog` alert routed to an external dead man's switch service.

### 12. promtool reports lint problems

- **Severity:** low
- **Object:** `fragile.yaml`
- **Finding id:** `rules.promtool_lint`

Evidence:

-   FAILED:
- lint error 1 duplicate rule(s) found.
- Metric: PaymentsLatencyHigh
- Label(s):
- 	severity: page
- Might cause inconsistency while recording expressions

Next steps (read-only unless marked HUMAN-RUN):

- Resolve the lint findings (usually duplicate rules).

### 13. 6 alert(s) lack summary, description or runbook_url

- **Severity:** low
- **Object:** `fragile.yaml group/payments`
- **Finding id:** `rules.missing_annotations`

Evidence:

- Missing annotations: PaymentsLatencyHigh (description, runbook_url); PaymentsErrorsHigh (description, runbook_url); PaymentsInstanceErrors (runbook_url); PaymentsTargetDown (description, runbook_url); PaymentsReplicasChanging (description, runbook_url); PaymentsSpikyTraffic (description, runbook_url).

Next steps (read-only unless marked HUMAN-RUN):

- Add `summary` (one line), `description` (what is wrong, with {{ $value }} and the labels that matter) and `runbook_url`.

### 14. 1 recording rule(s) do not follow level:metric:operations

- **Severity:** low
- **Object:** `fragile.yaml group/payments`
- **Finding id:** `rules.recording_rule_naming`

Evidence:

- `payments_error_ratio`: suggested `<level>:http_requests:rate5m`

Next steps (read-only unless marked HUMAN-RUN):

- Recording rules should be named level:metric:operations (Prometheus naming practices), for example job:http_requests:rate5m.
- Proposed (HUMAN-RUN): rename in source control and update every rule, dashboard and alert that reads the old name; keep the old rule until consumers have moved. Blast radius: consumers of the old name go empty after the switch. Rollback: restore the old name and reload.

### 15. Matcher `namespace=~".*"` matches everything and filters nothing

- **Severity:** low
- **Object:** `fragile.yaml group/payments alert/PaymentsReplicasChanging`
- **Finding id:** `rules.catch_all_regex`

Evidence:

- expr: increase(kube_deployment_status_replicas{namespace=~".*", deployment="payments-api"}[10m]) > 3
- `namespace=~".*"`

Next steps (read-only unless marked HUMAN-RUN):

- Remove the matcher (it is usually a dashboard variable left at All) or replace it with the selection you meant.
- Proposed (HUMAN-RUN): fix the rule in source control, run `promtool check rules`, and reload. Blast radius: this rule only. Rollback: revert the rule file and reload.

### 16. Alert uses irate(), which only looks at the last two samples

- **Severity:** low
- **Object:** `fragile.yaml group/payments alert/PaymentsSpikyTraffic`
- **Finding id:** `rules.irate_in_alert`

Evidence:

- expr: sum by (job) (irate(http_requests_total{job="payments-api"}[5m])) > 500
- irate() reacts to single-scrape spikes, so the condition flips and resets `for:`; the Prometheus docs recommend rate() for alerts.

Next steps (read-only unless marked HUMAN-RUN):

- Use rate() over at least 2m.
- Proposed (HUMAN-RUN): change the rule in source control and reload. Blast radius: this alert becomes less jumpy. Rollback: revert and reload.

### 17. 1 alert(s) lack summary, description or runbook_url

- **Severity:** low
- **Object:** `fragile.yaml group/payments-tiers`
- **Finding id:** `rules.missing_annotations`

Evidence:

- Missing annotations: PaymentsLatencyHigh (description, runbook_url).

Next steps (read-only unless marked HUMAN-RUN):

- Add `summary` (one line), `description` (what is wrong, with {{ $value }} and the labels that matter) and `runbook_url`.

### Notes

- Reviewed 8 rule(s) (7 alerting, 1 recording) in 1 rule document(s); scrape interval assumed 30s.
- promtool 3.16.0 check rules: fragile.yaml OK.
- PromQL is inspected with a lightweight tokenizer, not a full parser; see references/checks.md for its limits.
