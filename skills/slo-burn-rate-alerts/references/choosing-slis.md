# Choosing SLIs

Sources: Google SRE Workbook, ["Implementing SLOs"](https://sre.google/workbook/implementing-slos/)
and ["Alerting on SLOs"](https://sre.google/workbook/alerting-on-slos/).

An SLI is the ratio of good events to all events. This skill takes the complementary pair: a
**bad-events** rate (`--errors`) and an **all-events** rate (`--total`), both with `{{range}}` as
the range, so the error ratio is bad / total and the error budget is 1 - objective.

## What makes a good SLI

- **Measured where users feel it.** A load balancer or ingress sees failures that never reach the
  pods (no ready endpoints, timeouts); pod metrics miss those. Client-side or prober metrics are
  closer still, but noisier.
- **Counts events, not time.** Request-based SLIs scale with impact: a 1% failure for one hour costs
  less than a total outage for the same hour. Time-based "good minutes" SLIs need a definition of
  a bad minute and hide partial outages.
- **Excludes what users do not see.** Health checks, probers you count separately, and internal
  batch traffic dilute the ratio.
- **Same labels on both sides.** `bad / total` matches series by labels. Use the same aggregation
  (`sum`, or `sum by (route)` on both) so every bad series has a total series.

## Common SLI types and PromQL shapes

| SLI | Bad events (`--errors`) | All events (`--total`) |
|---|---|---|
| Availability (HTTP) | `sum(rate(http_requests_total{job="checkout",code=~"5.."}[{{range}}]))` | `sum(rate(http_requests_total{job="checkout"}[{{range}}]))` |
| Availability (gRPC) | `sum(rate(grpc_server_handled_total{grpc_service="shop.Checkout",grpc_code=~"Unknown\|Internal\|Unavailable\|DeadlineExceeded"}[{{range}}]))` | `sum(rate(grpc_server_handled_total{grpc_service="shop.Checkout"}[{{range}}]))` |
| Latency (histogram) | `sum(rate(http_request_duration_seconds_count{job="checkout"}[{{range}}])) - sum(rate(http_request_duration_seconds_bucket{job="checkout",le="0.3"}[{{range}}]))` | `sum(rate(http_request_duration_seconds_count{job="checkout"}[{{range}}]))` |
| Batch / pipeline | `sum(rate(batch_jobs_total{result="failed"}[{{range}}]))` | `sum(rate(batch_jobs_total[{{range}}]))` |

Notes:

- **Which codes are bad?** 5xx are the service's fault. 429 (throttling) usually counts as bad if
  users see it. Most 4xx are client errors and should not spend the budget, but watch for a
  release that turns 5xx into 4xx.
- **Latency thresholds must be bucket boundaries.** `le="0.3"` works only if the histogram has a
  0.3s bucket; otherwise the series does not exist. With native histograms use
  `histogram_fraction(0, 0.3, ...)` instead.
- **Latency SLOs use a percentage of requests**, for example "99.5% of requests faster than 300ms",
  not a percentile of latency, so they fit the same budget math.
- **Several SLOs per service** (availability and latency): generate one rules file per SLO and pass
  `--labels slo=availability` or `--labels slo=latency` so the recording rules do not collide.

## Objective and window

- Start from what users already get (the last few weeks of the SLI) and what they need, not from
  "nines". A target the service never meets produces permanent alerts; one far above what users need
  wastes engineering time.
- Rolling 28- or 30-day windows are the most common. A 28-day window always contains four of
  each weekday; the burn rates here were derived for 30 days (see
  [why-multiple-windows.md](why-multiple-windows.md)).
- Write down the error budget policy (what happens when the budget is spent) together with the SLO.
