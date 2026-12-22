# Blameless culture

Source: Google SRE book, chapter 15, ["Postmortem Culture: Learning from Failure"](https://sre.google/sre-book/postmortem-culture/).

## What the chapter says

- A postmortem is a written record of an incident: its impact, the actions taken to mitigate or
  resolve it, its causes, and follow-up actions to prevent recurrence. Writing one "is not
  punishment"; it is a learning opportunity.
- "Blameless postmortems are a tenet of SRE culture." A blameless postmortem focuses on the
  contributing causes "without indicting any individual or team for bad or inappropriate
  behavior", and assumes everyone "had good intentions and did the right thing with the
  information they had".
- Blame makes people hide problems: if finger pointing prevails, issues are not brought to light.
  "You can't 'fix' people, but you can fix systems and processes to better support people making
  the right choices."
- Common triggers for writing one: user-visible downtime or degradation beyond a threshold, data
  loss of any kind, on-call intervention (rollback, traffic rerouting), resolution time above a
  threshold, and monitoring failures (manual discovery). Agree the triggers before incidents.
- Every postmortem is reviewed. Review questions from the chapter: was key incident data
  collected, are the impact assessments complete, was the cause analysis deep enough, are the
  action items appropriate and prioritized, was the outcome shared?

## Writing blamelessly

| Blameful | Blameless |
|---|---|
| Bob deployed a bad build. | Build 2.4.0 reached production; the pipeline had no error-rate gate. |
| The engineer failed to check the dashboard. | The dashboard linked from the alert did not show cart latency. |
| They should have used the canary. | The canary step was optional and skipped under time pressure. |
| Human error caused the outage. | The command accepted a production target without confirmation. |
| It was simply a matter of reading the runbook. | The runbook step was on page 4 and not linked from the alert. |
| Be more careful when deploying. (action item) | Block deploys when the canary error rate exceeds 1%. (action item) |

Guidelines:

- **Roles, not names**, in the narrative and timeline: on-call engineer, incident commander,
  release manager. Names belong in the authors list and as action-item owners.
- **Describe what people knew at the time.** Explain why an action made sense with the
  information available; hindsight words ("obviously", "just", "simply") hide that.
- **Avoid counterfactuals.** "Should have" describes a world that did not happen; describe the
  conditions that existed and what would change them.
- **Quantify.** Impact in numbers and durations, times in UTC.
- **System action items.** Every action item changes a system or process, has one owner, a
  priority and a due date, and is tracked.

`scripts/blameless-lint.sh` checks most of these mechanically; a human review still decides.
