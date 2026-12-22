# Postmortem: checkout errors after the 2.4.0 release

- **Status:** In review
- **Incident date:** 2026-01-01
- **Authors:** @alice, payments-team
- **Incident commander:** @bob
- **Severity:** SEV2

All times are UTC.

## Summary

From 10:48 to 11:22 UTC on 2026-01-01, checkout returned errors for about 9% of requests after the
2.4.0 release. Rolling back to 2.3.9 restored service.

## Impact

- 34 minutes of degraded checkout (10:48 to 11:22 UTC).
- 9.1% of checkout requests failed with HTTP 503 at the peak; about 4,200 orders failed and 2,900 were retried successfully.
- 38% of the 30-day error budget for the 99.9% checkout availability SLO was spent.
- 27 support tickets.

## Timeline

| Time (UTC) | Event |
|---|---|
| 10:40 | The deploy pipeline releases checkout 2.4.0 to the shop namespace. |
| 10:45 | The new-cart feature flag is enabled for 50% of users. |
| 10:48 | Readiness probes on the new pods start failing with HTTP 503. |
| 10:50 | CheckoutHighErrorRate pages the on-call engineer. |
| 11:05 | The incident commander opens the incident channel. |
| 11:20 | The on-call engineer rolls back checkout to 2.3.9. |
| 11:22 | Error rate is back under 0.1%. |

## Contributing factors

- The 2.4.0 release changed the cart service client timeout from 5s to 500ms, and the change was not visible in the release notes.
- The new-cart feature flag doubled calls to the cart service at the same time as the release.
- The canary stage checks only pod readiness, not the error rate of real traffic, so the regression reached all replicas.
- The dashboards linked from the alert did not show cart service latency, which delayed diagnosis by about 15 minutes.

## Detection

CheckoutHighErrorRate paged 2 minutes after the first failed readiness probe. The SLO burn-rate page
fired at 10:55, 5 minutes later.

## Response

The on-call engineer acknowledged within 3 minutes. Finding the cause took 20 minutes because the
release diff and the flag change were in different tools.

## Recovery

The rollback to 2.3.9 completed at 11:21 and the error rate recovered by 11:22, confirmed on the SLO dashboard.

## What went well

- The burn-rate alert and the error-rate alert both fired within 7 minutes.
- The rollback took 2 minutes with the documented runbook.

## Where we got lucky

- The incident happened during business hours, when the cart team was available.

## Action items

| Action | Type | Owner | Priority | Due date | Ticket |
|---|---|---|---|---|---|
| Gate the canary stage on the checkout error rate | prevent | payments-team | P1 | 2026-01-15 | SHOP-101 |
| Show cart service latency on the checkout alert dashboard | detect | @alice | P2 | 2026-01-22 | SHOP-102 |
| Record feature flag changes in the deploy timeline | detect | @carol | P2 | 2026-01-29 | SHOP-103 |
| Require release notes to list client timeout changes | prevent | @bob | P3 | 2026-02-05 | SHOP-104 |
