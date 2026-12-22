## Incident timeline

Context: `n/a` · Scope: Kubernetes events, Alertmanager alerts, change log · Generated: 2026-01-01T12:00:00Z · Replay of a saved capture

**1 problem(s) found.**

| # | Severity | Object | Finding |
|---|---|---|---|
| 1 | low | changes | 1 change log entry has no timezone; it was read as UTC |
| 2 | info | changes | 2 change(s) in the hour before the first alert |
| 3 | info | timeline | Timeline: 11 entries from 2026-01-01T10:40:00Z to 2026-01-01T11:21:00Z (41m) |

### 1. 1 change log entry has no timezone; it was read as UTC

- **Severity:** low
- **Object:** `changes`
- **Finding id:** `postmortem.ambiguous_time`

Evidence:

- Entry 3: time "2026-01-01 11:20:00" (roll back checkout to 2.3.9)

Next steps (read-only unless marked HUMAN-RUN):

- Add Z or a UTC offset to every change log time and rerun; a wrong assumption reorders the timeline.

### 2. 2 change(s) in the hour before the first alert

- **Severity:** info
- **Object:** `changes`
- **Finding id:** `postmortem.change_before_alert`

Evidence:

- 2026-01-01T10:40:00Z: deploy checkout 2.4.0 to shop (image ghcr.io/example/checkout:2.4.0) (actor: ci-pipeline), 10m12s before CheckoutHighErrorRate fired
- 2026-01-01T10:45:00Z: enable feature flag new-cart for 50% of users (actor: release-manager), 5m12s before CheckoutHighErrorRate fired

Next steps (read-only unless marked HUMAN-RUN):

- Examine each change as a possible contributing factor: what it changed, how it was tested and rolled out, and why the risk was not visible. Describe the change and the process, not the person.

### 3. Timeline: 11 entries from 2026-01-01T10:40:00Z to 2026-01-01T11:21:00Z (41m)

- **Severity:** info
- **Object:** `timeline`
- **Finding id:** `postmortem.timeline`

Evidence:

- Kubernetes events: 7 objects (53 occurrences) collapsed into 6 entries with count and first/last seen
- Alerts: 2 firing episodes, 0 resolved in the data, 2 still active at export
- Changes: 3 change log entries

Next steps (read-only unless marked HUMAN-RUN):

- Copy the table in the notes into the postmortem's Timeline section and add what the sources cannot show: who was paged and when, decisions, and communications.
- Keep every time in UTC; check the draft with scripts/blameless-lint.sh.

### Notes

- Kubernetes events expire after the API server's --event-ttl (1h by default): capture them during the incident (scripts/timeline.sh -n <namespace> --save-dir <dir>) or keep them in an event archive.
- Timeline (UTC), oldest first:

| Time (UTC) | Source | Event | Details |
|---|---|---|---|
| 2026-01-01T10:40:00Z | change | deploy checkout 2.4.0 to shop (image ghcr.io/example/checkout:2.4.0) | actor: ci-pipeline |
| 2026-01-01T10:40:30Z | k8s event | Normal ScalingReplicaSet deployment/shop/checkout | Scaled up replica set checkout-6d8f7c9b5 from 0 to 1 |
| 2026-01-01T10:40:31Z | k8s event | Normal Scheduled pod/shop/checkout-6d8f7c9b5-x7k2p | Successfully assigned shop/checkout-6d8f7c9b5-x7k2p to worker-1 |
| 2026-01-01T10:41:10Z | k8s event | Normal Pulled pod/shop/checkout-6d8f7c9b5-x7k2p | Successfully pulled image "ghcr.io/example/checkout:2.4.0" in 2.1s |
| 2026-01-01T10:45:00Z | change | enable feature flag new-cart for 50% of users | actor: release-manager |
| 2026-01-01T10:48:00Z | k8s event | Warning Unhealthy pod/shop/checkout-6d8f7c9b5-x7k2p | Readiness probe failed: HTTP probe failed with statuscode: 503 (x35, last 2026-01-01T11:30:00Z) |
| 2026-01-01T10:50:12Z | alert | firing: CheckoutHighErrorRate | severity=page namespace=shop service=checkout: checkout 5xx ratio above 5% for 5 minutes (still active at export) |
| 2026-01-01T10:51:00Z | k8s event | Warning BackOff pod/shop/checkout-6d8f7c9b5-x7k2p | Back-off restarting failed container app in pod checkout-6d8f7c9b5-x7k2p_shop(0b1c2d3e) (x14, last 2026-01-01T11:18:00Z) |
| 2026-01-01T10:55:00Z | alert | firing: ErrorBudgetBurnPage | severity=page service=checkout: checkout is burning its error budget fast (still silenced at export) |
| 2026-01-01T11:20:00Z | change | roll back checkout to 2.3.9 | actor: on-call (no timezone in the source; read as UTC) |
| 2026-01-01T11:21:00Z | k8s event | Normal Killing pod/shop/checkout-6d8f7c9b5-x7k2p | Stopping container app |

### Data gaps

- change log entry 4 has no parseable time ("soon"); skipped
