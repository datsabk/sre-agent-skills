## Prometheus alert rule review

Context: `n/a` · Scope: rule files prometheusrule.yaml · Generated: 2026-01-01T12:00:00Z · Replay of a saved capture

**7 problem(s) found.**

| # | Severity | Object | Finding |
|---|---|---|---|
| 1 | high | prometheusrule.yaml PrometheusRule/shop/shop-broken | promtool check rules failed: Prometheus would refuse this file |
| 2 | high | prometheusrule.yaml PrometheusRule/shop/shop-broken group/shop.broken | Group name `shop.broken` is repeated in the same file |
| 3 | high | prometheusrule.yaml PrometheusRule/shop/shop-broken group/shop.broken alert/ShopCheckoutDown | Expression is empty or has unbalanced brackets |
| 4 | medium | prometheusrule.yaml PrometheusRule/shop/shop-pods group/shop.pods alert/ShopPodRestarting | Templates use $labels.pod, but the expression's aggregation removes it |
| 5 | low | all inputs | No alert uses absent() or absent_over_time() |
| 6 | low | all inputs | No always-firing heartbeat alert (dead man's switch) |
| 7 | low | prometheusrule.yaml PrometheusRule/shop/shop-pods group/shop.pods alert/ShopMemoryGrowing | rate() is applied to `container_memory_working_set_bytes`, which does not look like a counter |

### 1. promtool check rules failed: Prometheus would refuse this file

- **Severity:** high
- **Object:** `prometheusrule.yaml PrometheusRule/shop/shop-broken`
- **Finding id:** `rules.promtool_failed`

Evidence:

-   FAILED:
- prometheusrule.yaml PrometheusRule/shop/shop-broken: 8:19: group "shop.broken", rule 1, "ShopCheckoutDown": could not parse expression: 1:61: parse error: unclosed left parenthesis
- prometheusrule.yaml PrometheusRule/shop/shop-broken: 0:0: groupname: "shop.broken" is repeated in the same file

Next steps (read-only unless marked HUMAN-RUN):

- Fix the errors promtool reports; Prometheus keeps the previous rules if a reload fails, so new rules silently never load.

### 2. Group name `shop.broken` is repeated in the same file

- **Severity:** high
- **Object:** `prometheusrule.yaml PrometheusRule/shop/shop-broken group/shop.broken`
- **Finding id:** `rules.duplicate_group_name`

Evidence:

- Prometheus refuses to load a rule file whose group names repeat.

Next steps (read-only unless marked HUMAN-RUN):

- Rename or merge the groups, then run `promtool check rules`.

### 3. Expression is empty or has unbalanced brackets

- **Severity:** high
- **Object:** `prometheusrule.yaml PrometheusRule/shop/shop-broken group/shop.broken alert/ShopCheckoutDown`
- **Finding id:** `rules.invalid_expression`

Evidence:

- expr: sum(rate(checkout_requests_total{namespace="shop"}[5m]) == 0

Next steps (read-only unless marked HUMAN-RUN):

- Fix the expression and validate it with `promtool check rules <file>`.

### 4. Templates use $labels.pod, but the expression's aggregation removes it

- **Severity:** medium
- **Object:** `prometheusrule.yaml PrometheusRule/shop/shop-pods group/shop.pods alert/ShopPodRestarting`
- **Finding id:** `rules.label_removed_by_aggregation`

Evidence:

- expr: sum by (namespace) (increase(kube_pod_container_status_restarts_total{namespace="shop"}[15m])) > 3
- Labels left after the aggregation: namespace.
- `$labels` holds only the expression's output labels (not the rule's own `labels:`), so these render as empty strings.

Next steps (read-only unless marked HUMAN-RUN):

- Add `pod` to the by () clause, or stop using it in the annotations.
- Proposed (HUMAN-RUN): fix the rule in source control, run `promtool check rules`, and reload. Blast radius: adding a by label can split one alert into several. Rollback: revert the rule file and reload.

### 5. No alert uses absent() or absent_over_time()

- **Severity:** low
- **Object:** `all inputs`
- **Finding id:** `rules.no_absent_alerts`

Evidence:

- When a target disappears from service discovery, its series vanish and threshold alerts on them stay silent.

Next steps (read-only unless marked HUMAN-RUN):

- Add absent() alerts for the metrics you cannot afford to lose, for example `absent(up{job="payments-api"})` with `for: 10m`.

### 6. No always-firing heartbeat alert (dead man's switch)

- **Severity:** low
- **Object:** `all inputs`
- **Finding id:** `rules.no_deadman_switch`

Evidence:

- None of the 4 alerts is `vector(1)`; if Prometheus, rule evaluation or Alertmanager stops, nothing notices.

Next steps (read-only unless marked HUMAN-RUN):

- If the heartbeat lives in another rule file, ignore this; otherwise add an always-firing `Watchdog` alert routed to an external dead man's switch service.

### 7. rate() is applied to `container_memory_working_set_bytes`, which does not look like a counter

- **Severity:** low
- **Object:** `prometheusrule.yaml PrometheusRule/shop/shop-pods group/shop.pods alert/ShopMemoryGrowing`
- **Finding id:** `rules.rate_on_gauge`

Evidence:

- expr: rate(container_memory_working_set_bytes{namespace="shop", container!=""}[10m]) > 1e6
- `container_memory_working_set_bytes` does not end in _total, _count, _sum or _bucket; if it is a counter, its exporter breaks the _total naming convention.
- rate(), irate(), increase() and resets() are only meaningful for counters; on a gauge every decrease is treated as a counter reset.

Next steps (read-only unless marked HUMAN-RUN):

- For gauges use deriv() or delta() for change, or avg_over_time()/max_over_time() for level; if `container_memory_working_set_bytes` is a native histogram, ignore this.
- Proposed (HUMAN-RUN): change the rule in source control, run `promtool check rules`, and reload. Blast radius: this rule only. Rollback: revert the rule file and reload.

### Notes

- Reviewed 5 rule(s) (4 alerting, 1 recording) in 2 rule document(s); scrape interval assumed 30s.
- promtool 3.16.0 check rules: prometheusrule.yaml PrometheusRule/shop/shop-pods OK, prometheusrule.yaml PrometheusRule/shop/shop-broken FAILED.
- PromQL is inspected with a lightweight tokenizer, not a full parser; see references/checks.md for its limits.
