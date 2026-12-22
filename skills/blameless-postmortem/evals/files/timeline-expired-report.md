## Incident timeline

Context: `n/a` · Scope: Kubernetes events, Alertmanager alerts · Generated: 2026-01-01T12:00:00Z · Replay of a saved capture

**1 problem(s) found.**

| # | Severity | Object | Finding |
|---|---|---|---|
| 1 | medium | events | Kubernetes events start 3h16m after the first alert; earlier events have probably expired |
| 2 | info | timeline | Timeline: 4 entries from 2026-01-01T08:05:00Z to 2026-01-01T11:25:00Z (3h20m) |

### 1. Kubernetes events start 3h16m after the first alert; earlier events have probably expired

- **Severity:** medium
- **Object:** `events`
- **Finding id:** `postmortem.events_may_have_expired`

Evidence:

- First alert: 2026-01-01T08:05:00Z (CheckoutHighErrorRate)
- Earliest Kubernetes event: 2026-01-01T11:21:00Z
- The API server keeps events only for --event-ttl, 1h by default

Next steps (read-only unless marked HUMAN-RUN):

- Look for the missing events in an event archive (an event exporter or log pipeline), if the cluster has one.
- During the next incident, capture events early: scripts/timeline.sh -n <namespace> --save-dir <dir>

### 2. Timeline: 4 entries from 2026-01-01T08:05:00Z to 2026-01-01T11:25:00Z (3h20m)

- **Severity:** info
- **Object:** `timeline`
- **Finding id:** `postmortem.timeline`

Evidence:

- Kubernetes events: 2 objects (6 occurrences) collapsed into 2 entries with count and first/last seen
- Alerts: 1 firing episodes, 1 resolved in the data, 0 still active at export

Next steps (read-only unless marked HUMAN-RUN):

- Copy the table in the notes into the postmortem's Timeline section and add what the sources cannot show: who was paged and when, decisions, and communications.
- Keep every time in UTC; check the draft with scripts/blameless-lint.sh.

### Notes

- Kubernetes events expire after the API server's --event-ttl (1h by default): capture them during the incident (scripts/timeline.sh -n <namespace> --save-dir <dir>) or keep them in an event archive.
- No change log given (--changes FILE).
- Timeline (UTC), oldest first:

| Time (UTC) | Source | Event | Details |
|---|---|---|---|
| 2026-01-01T08:05:00Z | alert | firing: CheckoutHighErrorRate | severity=page namespace=shop service=checkout: checkout 5xx ratio above 5% for 5 minutes |
| 2026-01-01T09:47:30Z | alert | resolved: CheckoutHighErrorRate | after 1h42m |
| 2026-01-01T11:21:00Z | k8s event | Normal Killing pod/shop/checkout-6d8f7c9b5-x7k2p | Stopping container app |
| 2026-01-01T11:25:00Z | k8s event | Warning Unhealthy pod/shop/checkout-6d8f7c9b5-x7k2p | Readiness probe failed: HTTP probe failed with statuscode: 503 (x5, last 2026-01-01T11:30:00Z) |
