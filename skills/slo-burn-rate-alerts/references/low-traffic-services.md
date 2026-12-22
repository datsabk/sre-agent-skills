# Low-traffic services and burn-rate alerts

Source: Google SRE Workbook, ["Alerting on SLOs"](https://sre.google/workbook/alerting-on-slos/),
section "Low-Traffic Services and Error Budget Alerting".

## The problem

Burn-rate alerts divide bad events by all events. With few events, one failure is a large ratio:

- At 10 requests per hour and a 99.9% objective, one failed request is a 10% hourly error rate, a
  100x burn, so the 14.4x page fires at once. It spends about 14% of a 30-day budget, because the
  whole month allows only about 7 failed requests.
- `slo-burn-rate.sh --explain` prints, for every condition, the number of events per long window
  below which a single bad event fires it. For 99.9%: 70 per hour (page, 1h), 167 per 6h, 334 per
  day and 1000 per 3 days.
- Natural quiet periods (nights, weekends) make a busy service behave like a low-traffic one for
  hours at a time.
- With no traffic at all the ratio is 0/0: the recording rules return no data, and no alert fires.

## Mitigations from the workbook

1. **Generate artificial traffic.** Probers or synthetic transactions add a steady signal. Downsides:
   they cover only some request types, and successful synthetic requests can hide real user
   failures, so keep them in a separate SLI or label.
2. **Combine services.** Monitor related low-traffic services (one product, one binary, one shared
   backend) as one SLO. A total failure of one member may then not be significant on its own, so
   keep longer-window alerts per member.
3. **Change the service.** Client retries with exponential backoff and jitter, and fallback paths
   that queue work for later, lower the user impact of a single failure and leave more budget.
4. **Lower the SLO or lengthen the window.** If a handful of failures should not wake anyone, the
   users are probably equally happy with a lower objective. This is a product decision; agree it
   with the service's stakeholders.

In practice teams combine several of these.

## Prometheus-side guards (use with care)

These are common practice, not part of the workbook; each trades recall for precision.

- **Minimum traffic condition.** Require enough events before paging:

  ```promql
  (slo:sli_error:ratio_rate1h{service="checkout"} > 0.0144 and slo:sli_error:ratio_rate5m{service="checkout"} > 0.0144)
    and on() sum(increase(http_requests_total{job="checkout"}[1h])) >= 100
  ```

  A total outage of a quiet service then may not page. Add a separate symptom alert (for example
  a prober failing, or `absent()`/zero traffic when traffic is expected).
- **Ticket instead of page** for the fast conditions of a low-traffic SLO, keeping pages for an
  aggregated SLO.
- **Short `for:` clauses** filter single-scrape blips but delay every page (see
  [why-multiple-windows.md](why-multiple-windows.md)).

## Zero errors versus no data

If the bad-events series does not exist until the first error (common for `code="500"`
counters), the ratio is empty rather than 0, which dashboards show as "no data". Alerts behave
correctly, but if you need a 0, add `or vector(0)` inside the bad-events `sum` only when the
expression has no `by` clause, or initialize the counter with a 0 sample in the application.
