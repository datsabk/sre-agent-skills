# Why multiple windows and burn rates

Source: Google SRE Workbook, chapter 5, ["Alerting on SLOs"](https://sre.google/workbook/alerting-on-slos/).
The chapter walks through six alerting strategies and scores each on precision, recall,
detection time and reset time. This file summarizes the reasoning behind the rules this skill emits.

## The progression in the chapter

| # | Strategy | What goes wrong |
|---|---|---|
| 1 | Error rate >= SLO threshold over a short window (10m) | Fires on events that spend a tiny share of the budget (poor precision) |
| 2 | Same threshold over a long window (36h) | Good precision, but keeps firing for up to 36h after a total outage ends (poor reset time) |
| 3 | Short window plus a `for:` duration | Duration does not scale with severity: a 100% outage and a 0.2% blip wait equally long (poor recall and detection) |
| 4 | Burn-rate alert: 14.4x over 1h (2% of a 30-day budget) | Misses slower burns that still exhaust the budget; reset time about 58 minutes |
| 5 | Several burn rates (2% in 1h, 5% in 6h page; 10% in 3d ticket) | Reset time still long; one outage can trigger several alerts |
| 6 | **Multiwindow, multi-burn-rate**: each condition also requires a short window (1/12 of the long one) over the same threshold | Recommended: good precision, recall and detection; resets soon after the errors stop |

## The parameters

Burn rate is the error ratio divided by the error budget (1 - objective). At burn rate `b` a
budget for window `W` lasts `W / b`, and a condition with long window `L` fires after `b x L / W`
of the budget is spent (for any constant error rate above the threshold).

| Severity | Long window | Short window | Burn rate | Budget spent (30d) | Threshold at 99.9% | Detection at 100% errors |
|---|---|---|---|---|---|---|
| Page | 1h | 5m | 14.4 | 2% | 0.0144 | 52s |
| Page | 6h | 30m | 6 | 5% | 0.006 | 2m10s |
| Ticket | 1d | 2h | 3 | 10% | 0.003 | 4m19s |
| Ticket | 3d | 6h | 1 | 10% | 0.001 | 4m19s |

The chapter's Table 5-8 ("Recommended parameters for a 99.9% SLO alerting configuration") lists
three rows: the two page rows and the 3d/6h ticket. Its example rule for approach 6 adds a second
ticket condition, 3x over 24h and 2h, which is the 1d/2h row above. The same four conditions are the
defaults of widely used generators such as Sloth (`google-30d` windows) and the Kubernetes mixin's
API server alerts.

## Short windows and reset time

Without the short window, a 1h condition keeps firing for up to an hour after a total outage ends,
because the 1h ratio still contains the outage. Requiring the 5m ratio to be above the same
threshold stops the alert within about 5 minutes of recovery. `tests/slo-burn-rate-alerts/promtool/`
contains promtool unit tests that show this: a 3-minute total outage pages, keeps paging through
the 6x/30m condition while the spike is inside the 30m window, and stops once both short windows
are clean, although the 1h and 6h ratios still include the spike.

## `for:` clauses

The workbook does not use `for:` on these alerts (footnote: duration clauses can help filter very
short noise, with the costs listed for approach 3). Some generators add short ones (the Kubernetes
mixin uses 2m, 15m, 1h and 3h). Adding `for:` delays every page by that duration; prefer fixing the
SLI or the traffic problem first ([low-traffic-services.md](low-traffic-services.md)).

## Avoiding duplicate notifications

A fast burn also satisfies the slower conditions, so the page and the ticket often fire together
(the chapter calls this out and recommends suppression). Inhibit the ticket while the page fires:

```yaml
# alertmanager.yml (excerpt)
inhibit_rules:
  - source_matchers: ['alertname="ErrorBudgetBurnPage"']
    target_matchers: ['alertname="ErrorBudgetBurnTicket"']
    equal: [service, slo]
```

Route `severity="page"` to the paging receiver and `severity="ticket"` to a ticket queue; pages and
tickets are the only notifications that should ask a human to act.

## Windows other than 30 days

The burn rates come from a 30-day window. Over 28 days the same rates spend 2.14%, 5.36%, 10.71%
and 10.71% of the budget before firing, which is close enough for most teams; `--explain` prints
the exact numbers. To keep exactly 2/5/10/10%, scale each burn rate by `W / 30d` (Sloth's
`google-28d` windows do this). Very short windows (a week) make the 3d ticket spend almost half the
budget before it fires.

## Extreme objectives

- **Low objectives** (below about 93%): the 14.4x threshold exceeds 1, so it can never fire (the
  chapter's example: at 90%, a total outage spends only 1.4% of the budget per hour). The script
  reports `slo.alert_cannot_fire`.
- **High objectives** (99.99% and above): a total outage exhausts a 30-day 99.999% budget in about
  26 seconds, faster than scrape and notification pipelines. Alerts cannot defend such an SLO;
  progressive rollouts and design can.

## Cost of the long windows

`rate(x[3d])` reads three days of samples on every rule evaluation. For services with many series,
watch `prometheus_rule_group_last_duration_seconds` for the group. Averaging the short-window
ratios to build the long ones is not equivalent (an average of ratios is not the ratio of sums); if
you need to optimize, record `sum(rate(...[5m]))` for bad and total separately and compute longer
windows from those with `sum_over_time`, keeping the division last.
