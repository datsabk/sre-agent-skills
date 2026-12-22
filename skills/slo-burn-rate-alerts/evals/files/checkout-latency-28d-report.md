## SLO burn-rate alerts

Context: `n/a` · Scope: SLO checkout, 99.5% over 28d · Generated: 2026-01-01T12:00:00Z · Replay of a saved capture

**No problems found** (informational items only).

| # | Severity | Object | Finding |
|---|---|---|---|
| 1 | info | slo/checkout | Error budget: 0.5% of events, or 201.6 minutes of total outage per 28d |
| 2 | info | slo/checkout alert/ErrorBudgetBurnPage 1h/5m | Page: 14.4x burn over 1h and 5m fires after 2.14% of the budget is spent |
| 3 | info | slo/checkout alert/ErrorBudgetBurnPage 6h/30m | Page: 6x burn over 6h and 30m fires after 5.36% of the budget is spent |
| 4 | info | slo/checkout alert/ErrorBudgetBurnTicket 1d/2h | Ticket: 3x burn over 1d and 2h fires after 10.71% of the budget is spent |
| 5 | info | slo/checkout alert/ErrorBudgetBurnTicket 3d/6h | Ticket: 1x burn over 3d and 6h fires after 10.71% of the budget is spent |

### 1. Error budget: 0.5% of events, or 201.6 minutes of total outage per 28d

- **Severity:** info
- **Object:** `slo/checkout`
- **Finding id:** `slo.error_budget`

Evidence:

- Objective: 99.5% of events are good over a rolling 28d window
- Error budget: 0.005 of events (0.5%)
- As downtime: 201.6 minutes per 28d; a total outage (a 200x burn) uses it up in 3h21m
- Bad events: sum(rate(http_request_duration_seconds_count{job="checkout"}[{{range}}])) - sum(rate(http_request_duration_seconds_bucket{job="checkout",le="0.3"}[{{range}}]))
- All events: sum(rate(http_request_duration_seconds_count{job="checkout"}[{{range}}]))
- Static labels on every rule: service=checkout, slo=latency, team=payments

Next steps (read-only unless marked HUMAN-RUN):

- Check that the SLI counts what users experience (references/choosing-slis.md).
- Print the rules without --explain, save them to a file, then run: promtool check rules <file>

### 2. Page: 14.4x burn over 1h and 5m fires after 2.14% of the budget is spent

- **Severity:** info
- **Object:** `slo/checkout alert/ErrorBudgetBurnPage 1h/5m`
- **Finding id:** `slo.page_fast_burn`

Evidence:

- Condition: slo:sli_error:ratio_rate1h > 0.072 and slo:sli_error:ratio_rate5m > 0.072 (14.4 x 0.005)
- Budget spent when it fires: 2.14% (14.4 x 1h / 28d), for any constant error rate above the threshold
- Time to exhaustion at 14.4x: 1d22h (28d / 14.4)
- Detection time at 100% errors: 4m19s (0.072 x 1h), plus scrape and rule-evaluation delay
- Reset time: stops firing about 5m after the errors stop (the short window)
- Low traffic: below 14 events per 1h, one bad event alone exceeds the threshold

### 3. Page: 6x burn over 6h and 30m fires after 5.36% of the budget is spent

- **Severity:** info
- **Object:** `slo/checkout alert/ErrorBudgetBurnPage 6h/30m`
- **Finding id:** `slo.page_slow_burn`

Evidence:

- Condition: slo:sli_error:ratio_rate6h > 0.03 and slo:sli_error:ratio_rate30m > 0.03 (6 x 0.005)
- Budget spent when it fires: 5.36% (6 x 6h / 28d), for any constant error rate above the threshold
- Time to exhaustion at 6x: 4d16h (28d / 6)
- Detection time at 100% errors: 10m48s (0.03 x 6h), plus scrape and rule-evaluation delay
- Reset time: stops firing about 30m after the errors stop (the short window)
- Low traffic: below 34 events per 6h, one bad event alone exceeds the threshold

### 4. Ticket: 3x burn over 1d and 2h fires after 10.71% of the budget is spent

- **Severity:** info
- **Object:** `slo/checkout alert/ErrorBudgetBurnTicket 1d/2h`
- **Finding id:** `slo.ticket_fast_burn`

Evidence:

- Condition: slo:sli_error:ratio_rate1d > 0.015 and slo:sli_error:ratio_rate2h > 0.015 (3 x 0.005)
- Budget spent when it fires: 10.71% (3 x 1d / 28d), for any constant error rate above the threshold
- Time to exhaustion at 3x: 9d8h (28d / 3)
- Detection time at 100% errors: 21m36s (0.015 x 1d), plus scrape and rule-evaluation delay
- Reset time: stops firing about 2h after the errors stop (the short window)
- Low traffic: below 67 events per 1d, one bad event alone exceeds the threshold

### 5. Ticket: 1x burn over 3d and 6h fires after 10.71% of the budget is spent

- **Severity:** info
- **Object:** `slo/checkout alert/ErrorBudgetBurnTicket 3d/6h`
- **Finding id:** `slo.ticket_slow_burn`

Evidence:

- Condition: slo:sli_error:ratio_rate3d > 0.005 and slo:sli_error:ratio_rate6h > 0.005 (1 x 0.005)
- Budget spent when it fires: 10.71% (1 x 3d / 28d), for any constant error rate above the threshold
- Time to exhaustion at 1x: 28d (28d / 1)
- Detection time at 100% errors: 21m36s (0.005 x 3d), plus scrape and rule-evaluation delay
- Reset time: stops firing about 6h after the errors stop (the short window)
- Low traffic: below 200 events per 3d, one bad event alone exceeds the threshold

### Notes

- Parameters from the Google SRE Workbook, "Alerting on SLOs" (multiwindow, multi-burn-rate alerts): page at 14.4x over 1h and 5m or 6x over 6h and 30m; ticket at 3x over 1d and 2h or 1x over 3d and 6h. Threshold = burn rate x (1 - objective).
- The workbook derived these burn rates for a 30-day window. Over 28d they spend 2.14%, 5.36%, 10.71%, 10.71% of the budget before firing (30d: 2%, 5%, 10%, 10%). Keep them, or scale each burn rate by 28d/30d to keep the workbook's percentages.
- The 5m recording rule needs a scrape interval of 75s or less (a rate() range of at least 4 scrapes).
- Route severity="page" to the pager and severity="ticket" to a ticket queue, and inhibit the ticket alert while the page alert fires for the same service (references/why-multiple-windows.md).
- --explain does not check the PromQL; without --explain the script validates the generated rules with promtool check rules when promtool is installed.
