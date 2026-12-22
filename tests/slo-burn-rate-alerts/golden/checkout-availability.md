## SLO burn-rate alerts

Context: `n/a` · Scope: SLO checkout, 99.9% over 30d · Generated: 2026-01-01T12:00:00Z · Replay of a saved capture

**No problems found** (informational items only).

| # | Severity | Object | Finding |
|---|---|---|---|
| 1 | info | slo/checkout | Error budget: 0.1% of events, or 43.2 minutes of total outage per 30d |
| 2 | info | slo/checkout alert/ErrorBudgetBurnPage 1h/5m | Page: 14.4x burn over 1h and 5m fires after 2% of the budget is spent |
| 3 | info | slo/checkout alert/ErrorBudgetBurnPage 6h/30m | Page: 6x burn over 6h and 30m fires after 5% of the budget is spent |
| 4 | info | slo/checkout alert/ErrorBudgetBurnTicket 1d/2h | Ticket: 3x burn over 1d and 2h fires after 10% of the budget is spent |
| 5 | info | slo/checkout alert/ErrorBudgetBurnTicket 3d/6h | Ticket: 1x burn over 3d and 6h fires after 10% of the budget is spent |

### 1. Error budget: 0.1% of events, or 43.2 minutes of total outage per 30d

- **Severity:** info
- **Object:** `slo/checkout`
- **Finding id:** `slo.error_budget`

Evidence:

- Objective: 99.9% of events are good over a rolling 30d window
- Error budget: 0.001 of events (0.1%)
- As downtime: 43.2 minutes per 30d; a total outage (a 1000x burn) uses it up in 43m12s
- Bad events: sum(rate(http_requests_total{job="checkout",code=~"5.."}[{{range}}]))
- All events: sum(rate(http_requests_total{job="checkout"}[{{range}}]))
- Static labels on every rule: service=checkout

Next steps (read-only unless marked HUMAN-RUN):

- Check that the SLI counts what users experience (references/choosing-slis.md).
- Print the rules without --explain, save them to a file, then run: promtool check rules <file>

### 2. Page: 14.4x burn over 1h and 5m fires after 2% of the budget is spent

- **Severity:** info
- **Object:** `slo/checkout alert/ErrorBudgetBurnPage 1h/5m`
- **Finding id:** `slo.page_fast_burn`

Evidence:

- Condition: slo:sli_error:ratio_rate1h > 0.0144 and slo:sli_error:ratio_rate5m > 0.0144 (14.4 x 0.001)
- Budget spent when it fires: 2% (14.4 x 1h / 30d), for any constant error rate above the threshold
- Time to exhaustion at 14.4x: 2d2h (30d / 14.4)
- Detection time at 100% errors: 52s (0.0144 x 1h), plus scrape and rule-evaluation delay
- Reset time: stops firing about 5m after the errors stop (the short window)
- Low traffic: below 70 events per 1h, one bad event alone exceeds the threshold

### 3. Page: 6x burn over 6h and 30m fires after 5% of the budget is spent

- **Severity:** info
- **Object:** `slo/checkout alert/ErrorBudgetBurnPage 6h/30m`
- **Finding id:** `slo.page_slow_burn`

Evidence:

- Condition: slo:sli_error:ratio_rate6h > 0.006 and slo:sli_error:ratio_rate30m > 0.006 (6 x 0.001)
- Budget spent when it fires: 5% (6 x 6h / 30d), for any constant error rate above the threshold
- Time to exhaustion at 6x: 5d (30d / 6)
- Detection time at 100% errors: 2m10s (0.006 x 6h), plus scrape and rule-evaluation delay
- Reset time: stops firing about 30m after the errors stop (the short window)
- Low traffic: below 167 events per 6h, one bad event alone exceeds the threshold

### 4. Ticket: 3x burn over 1d and 2h fires after 10% of the budget is spent

- **Severity:** info
- **Object:** `slo/checkout alert/ErrorBudgetBurnTicket 1d/2h`
- **Finding id:** `slo.ticket_fast_burn`

Evidence:

- Condition: slo:sli_error:ratio_rate1d > 0.003 and slo:sli_error:ratio_rate2h > 0.003 (3 x 0.001)
- Budget spent when it fires: 10% (3 x 1d / 30d), for any constant error rate above the threshold
- Time to exhaustion at 3x: 10d (30d / 3)
- Detection time at 100% errors: 4m19s (0.003 x 1d), plus scrape and rule-evaluation delay
- Reset time: stops firing about 2h after the errors stop (the short window)
- Low traffic: below 334 events per 1d, one bad event alone exceeds the threshold

### 5. Ticket: 1x burn over 3d and 6h fires after 10% of the budget is spent

- **Severity:** info
- **Object:** `slo/checkout alert/ErrorBudgetBurnTicket 3d/6h`
- **Finding id:** `slo.ticket_slow_burn`

Evidence:

- Condition: slo:sli_error:ratio_rate3d > 0.001 and slo:sli_error:ratio_rate6h > 0.001 (1 x 0.001)
- Budget spent when it fires: 10% (1 x 3d / 30d), for any constant error rate above the threshold
- Time to exhaustion at 1x: 30d (30d / 1)
- Detection time at 100% errors: 4m19s (0.001 x 3d), plus scrape and rule-evaluation delay
- Reset time: stops firing about 6h after the errors stop (the short window)
- Low traffic: below 1000 events per 3d, one bad event alone exceeds the threshold

### Notes

- Parameters from the Google SRE Workbook, "Alerting on SLOs" (multiwindow, multi-burn-rate alerts): page at 14.4x over 1h and 5m or 6x over 6h and 30m; ticket at 3x over 1d and 2h or 1x over 3d and 6h. Threshold = burn rate x (1 - objective).
- The 5m recording rule needs a scrape interval of 75s or less (a rate() range of at least 4 scrapes).
- Route severity="page" to the pager and severity="ticket" to a ticket queue, and inhibit the ticket alert while the page alert fires for the same service (references/why-multiple-windows.md).
- --explain does not check the PromQL; without --explain the script validates the generated rules with promtool check rules when promtool is installed.
