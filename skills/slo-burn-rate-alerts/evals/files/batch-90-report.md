## SLO burn-rate alerts

Context: `n/a` · Scope: SLO report-batch, 90% over 30d · Generated: 2026-01-01T12:00:00Z · Replay of a saved capture

**1 problem(s) found.**

| # | Severity | Object | Finding |
|---|---|---|---|
| 1 | high | slo/report-batch | 1 of 4 burn-rate conditions can never fire at a 90% objective |
| 2 | info | slo/report-batch | Error budget: 10% of events, or 4320 minutes of total outage per 30d |
| 3 | info | slo/report-batch alert/ErrorBudgetBurnPage 1h/5m | Page: 14.4x burn over 1h and 5m can never fire at this objective |
| 4 | info | slo/report-batch alert/ErrorBudgetBurnPage 6h/30m | Page: 6x burn over 6h and 30m fires after 5% of the budget is spent |
| 5 | info | slo/report-batch alert/ErrorBudgetBurnTicket 1d/2h | Ticket: 3x burn over 1d and 2h fires after 10% of the budget is spent |
| 6 | info | slo/report-batch alert/ErrorBudgetBurnTicket 3d/6h | Ticket: 1x burn over 3d and 6h fires after 10% of the budget is spent |

### 1. 1 of 4 burn-rate conditions can never fire at a 90% objective

- **Severity:** high
- **Object:** `slo/report-batch`
- **Finding id:** `slo.alert_cannot_fire`

Evidence:

- 14.4x over 1h/5m: threshold 1.44 > 1
- Maximum possible burn rate (every event failing): 10x

Next steps (read-only unless marked HUMAN-RUN):

- The workbook's burn rates assume objectives around 99.9% (see "Extreme Availability Goals" in the chapter); at this objective even a total outage cannot reach these thresholds.
- Proposed (HUMAN-RUN): lower the burn rates of the impossible conditions in the generated file (keep threshold = burn rate x 0.1 below 1, for example by spending the same budget share over a longer window), or agree a different objective with the service's stakeholders. Blast radius: only these alert rules. Rollback: restore the previous rules file.

### 2. Error budget: 10% of events, or 4320 minutes of total outage per 30d

- **Severity:** info
- **Object:** `slo/report-batch`
- **Finding id:** `slo.error_budget`

Evidence:

- Objective: 90% of events are good over a rolling 30d window
- Error budget: 0.1 of events (10%)
- As downtime: 4320 minutes per 30d; a total outage (a 10x burn) uses it up in 3d
- Bad events: sum(rate(batch_jobs_total{job="report-batch",result="failed"}[{{range}}]))
- All events: sum(rate(batch_jobs_total{job="report-batch"}[{{range}}]))
- Static labels on every rule: service=report-batch, team=reporting

Next steps (read-only unless marked HUMAN-RUN):

- Check that the SLI counts what users experience (references/choosing-slis.md).
- Print the rules without --explain, save them to a file, then run: promtool check rules <file>

### 3. Page: 14.4x burn over 1h and 5m can never fire at this objective

- **Severity:** info
- **Object:** `slo/report-batch alert/ErrorBudgetBurnPage 1h/5m`
- **Finding id:** `slo.page_fast_burn`

Evidence:

- Condition: slo:sli_error:ratio_rate1h > 1.44 and slo:sli_error:ratio_rate5m > 1.44 (14.4 x 0.1)
- Threshold 1.44 is above 1: even a total outage (100% errors) cannot reach it

### 4. Page: 6x burn over 6h and 30m fires after 5% of the budget is spent

- **Severity:** info
- **Object:** `slo/report-batch alert/ErrorBudgetBurnPage 6h/30m`
- **Finding id:** `slo.page_slow_burn`

Evidence:

- Condition: slo:sli_error:ratio_rate6h > 0.6 and slo:sli_error:ratio_rate30m > 0.6 (6 x 0.1)
- Budget spent when it fires: 5% (6 x 6h / 30d), for any constant error rate above the threshold
- Time to exhaustion at 6x: 5d (30d / 6)
- Detection time at 100% errors: 3h36m (0.6 x 6h), plus scrape and rule-evaluation delay
- Reset time: stops firing about 30m after the errors stop (the short window)
- Low traffic: below 2 events per 6h, one bad event alone exceeds the threshold

### 5. Ticket: 3x burn over 1d and 2h fires after 10% of the budget is spent

- **Severity:** info
- **Object:** `slo/report-batch alert/ErrorBudgetBurnTicket 1d/2h`
- **Finding id:** `slo.ticket_fast_burn`

Evidence:

- Condition: slo:sli_error:ratio_rate1d > 0.3 and slo:sli_error:ratio_rate2h > 0.3 (3 x 0.1)
- Budget spent when it fires: 10% (3 x 1d / 30d), for any constant error rate above the threshold
- Time to exhaustion at 3x: 10d (30d / 3)
- Detection time at 100% errors: 7h12m (0.3 x 1d), plus scrape and rule-evaluation delay
- Reset time: stops firing about 2h after the errors stop (the short window)
- Low traffic: below 4 events per 1d, one bad event alone exceeds the threshold

### 6. Ticket: 1x burn over 3d and 6h fires after 10% of the budget is spent

- **Severity:** info
- **Object:** `slo/report-batch alert/ErrorBudgetBurnTicket 3d/6h`
- **Finding id:** `slo.ticket_slow_burn`

Evidence:

- Condition: slo:sli_error:ratio_rate3d > 0.1 and slo:sli_error:ratio_rate6h > 0.1 (1 x 0.1)
- Budget spent when it fires: 10% (1 x 3d / 30d), for any constant error rate above the threshold
- Time to exhaustion at 1x: 30d (30d / 1)
- Detection time at 100% errors: 7h12m (0.1 x 3d), plus scrape and rule-evaluation delay
- Reset time: stops firing about 6h after the errors stop (the short window)
- Low traffic: below 10 events per 3d, one bad event alone exceeds the threshold

### Notes

- Parameters from the Google SRE Workbook, "Alerting on SLOs" (multiwindow, multi-burn-rate alerts): page at 14.4x over 1h and 5m or 6x over 6h and 30m; ticket at 3x over 1d and 2h or 1x over 3d and 6h. Threshold = burn rate x (1 - objective).
- The 5m recording rule needs a scrape interval of 75s or less (a rate() range of at least 4 scrapes).
- Route severity="page" to the pager and severity="ticket" to a ticket queue, and inhibit the ticket alert while the page alert fires for the same service (references/why-multiple-windows.md).
- --explain does not check the PromQL; without --explain the script validates the generated rules with promtool check rules when promtool is installed.
