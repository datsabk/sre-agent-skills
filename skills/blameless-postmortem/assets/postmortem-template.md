# Postmortem: <incident title>

<!--
Blameless postmortem template (sre-agent-skills, blameless-postmortem skill).
Write about systems and processes, not people: assume everyone acted with good
intentions on the information they had. Use roles (on-call engineer, incident
commander) instead of names in the narrative. All times in UTC.
Check the draft with: scripts/blameless-lint.sh <file>
-->

- **Status:** Draft | In review | Final
- **Incident date:** YYYY-MM-DD
- **Authors:** <names or team>
- **Incident commander:** <role or name>
- **Severity:** <SEV level>

## Summary

<!-- Two or three sentences: what happened, how long, how it was fixed. -->

## Impact

<!--
Quantify: who and how many were affected (users, requests, % of traffic),
start and end time (UTC) and duration, error rate, error budget spent,
data loss, support tickets. Numbers, not adjectives.
-->

## Timeline

<!--
All times UTC, oldest first. Start from scripts/timeline.sh output and add
pages, decisions, escalations and communications.
| Time (UTC) | Event |
|---|---|
-->

## Contributing factors

<!--
List every factor that made the incident possible or worse: the trigger,
latent conditions (design, configuration, missing safeguards), and gaps in
detection and response. There is rarely a single root cause.
-->

## Detection

<!-- How and when was the incident detected (alert, customer report)? How long after it started? What would have detected it sooner? -->

## Response

<!-- Who was engaged and how (roles), what helped and what slowed the response (tools, access, runbooks). -->

## Recovery

<!-- What restored service, when, and how it was verified. -->

## What went well

<!-- Practices, tools and decisions worth keeping. -->

## Where we got lucky

<!-- Things that limited the impact by chance rather than by design. Each one is a candidate action item. -->

## Action items

<!--
One row per item. Prefer changes to systems (guardrails, automation, alerts,
tests) over "be more careful". Every item needs an owner, a priority and a due date.
-->

| Action | Type | Owner | Priority | Due date | Ticket |
|---|---|---|---|---|---|
| <action> | prevent / detect / mitigate | <owner> | P1 | YYYY-MM-DD | <link> |
