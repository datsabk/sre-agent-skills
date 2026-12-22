# Contributing factors instead of a single root cause

Complex systems rarely fail for one reason. An incident usually needs a trigger (a change, a
traffic spike, a dependency failure) plus latent conditions that let the trigger cause harm, plus
gaps that slowed detection and recovery. Naming one "root cause" stops the analysis at the first
satisfying answer, often the last human action, and produces a single action item when several
safeguards were missing. The SRE book's postmortem chapter itself speaks of "contributing root
cause(s)" and asks reviewers whether the analysis went deep enough.

## A structure that works

List factors in four groups, each tied to evidence from the timeline:

| Group | Question | Example |
|---|---|---|
| Trigger | What started it? | Release 2.4.0 cut the cart client timeout from 5s to 500ms. |
| Latent conditions | What let the trigger cause harm? | The canary gate checked readiness only; the timeout change was not in the release notes; the feature flag doubled cart calls at the same time. |
| Detection | What delayed noticing it? | The 5xx alert waited 5 minutes; dashboards lacked cart latency. |
| Response and recovery | What delayed fixing it? | Release diff and flag history lived in different tools; rollback needed manual approval. |

Then write one or more action items per factor, typed as **prevent**, **detect** or **mitigate**.
A good postmortem usually has several factors and several action items; one factor and one action
item is a sign the analysis stopped early.

## Techniques

- **"How did it make sense at the time?"** For each human action in the timeline, write down what
  the person saw and why the action was reasonable. The gap between that and reality is a factor
  (missing signal, misleading dashboard, ambiguous runbook).
- **Five whys, branched.** Ask "why" repeatedly, but allow several answers per level and follow
  each branch; a single chain of whys converges on one cause by construction.
- **Change and timeline correlation.** `timeline.sh` reports changes in the hour before the first
  alert (`postmortem.change_before_alert`). A recent change is a lead: ask what it changed, how it
  was tested and rolled out, and why its risk was not visible.
- **Where we got lucky.** Each lucky break (business hours, a cautious rollout percentage, a
  spare replica) is a safeguard you do not have yet; turn it into an action item.

## Wording

- Prefer "contributing factors" for the section title (the lint flags "the root cause was ...").
- Keep factors about systems, processes and information, never about a person's character.
- If someone's action was part of the chain, describe the action and its context, and ask which
  safeguard would have caught it: review, automation, a confirmation step, a safer default.
