## Blameless postmortem lint

Context: `n/a` · Scope: postmortem (saved capture) · Generated: 2026-01-01T12:00:00Z · Replay of a saved capture

**16 problem(s) found.**

| # | Severity | Object | Finding |
|---|---|---|---|
| 1 | high | line 7 | A person is named as the cause (2 line(s)) |
| 2 | medium | document | Missing template sections: Contributing factors, Where we got lucky |
| 3 | medium | document | Times use several timezones: PST, UTC |
| 4 | medium | line 15 | Blame language: "failed to" (1x) |
| 5 | medium | line 15 | Blame language: "human error" (1x) |
| 6 | medium | line 16 | Blame language: "careless" (1x) |
| 7 | medium | line 30 | Blame language: "forgot to" (1x) |
| 8 | medium | section Action items | 2 of 3 action items lack an owner, priority or due date |
| 9 | medium | section Impact | Impact is not quantified (no numbers or durations) |
| 10 | low | document | Sections with no content: Recovery |
| 11 | low | line 13 | Single "root cause" framing |
| 12 | low | line 16 | Hindsight or minimizing word: "simply" (1x) |
| 13 | low | line 22 | Hindsight or minimizing word: "just" (1x) |
| 14 | low | line 7 | Hindsight or minimizing word: "obviously" (1x) |
| 15 | low | line 7 | Hindsight or minimizing word: "should have" (1x) |
| 16 | low | section Action items | 1 action item(s) rely on people being more careful |

### 1. A person is named as the cause (2 line(s))

- **Severity:** high
- **Object:** `line 7`
- **Finding id:** `postmortem.person_as_cause`

Evidence:

- Line 7: "Checkout was down because Bob deployed a bad build. Obviously the release should have been tested first." (names Bob)
- Line 16: "which was careless. It was simply a matter of looking at one graph. Bob's mistake caused the outage." (names Bob)

Next steps (read-only unless marked HUMAN-RUN):

- Name the action and the conditions, not the person: "a config change reached production without review" instead of "caused by <name>". Use roles in the timeline (on-call engineer, incident commander).
- Ask why the action made sense with the information available, and which safeguard was missing.

### 2. Missing template sections: Contributing factors, Where we got lucky

- **Severity:** medium
- **Object:** `document`
- **Finding id:** `postmortem.missing_sections`

Evidence:

- Missing: Contributing factors, Where we got lucky
- Found: Summary, Impact, Timeline, Detection, Response, Recovery, What went well, Action items

Next steps (read-only unless marked HUMAN-RUN):

- Add the missing sections from assets/postmortem-template.md; write "None" in a section that does not apply rather than dropping it.

### 3. Times use several timezones: PST, UTC

- **Severity:** medium
- **Object:** `document`
- **Finding id:** `postmortem.mixed_timezones`

Evidence:

- PST: line 21 "- 02:50 PST: the error-rate alert fired."
- UTC: line 20 "- 10:40 UTC: Bob deployed 2.4.0."

Next steps (read-only unless marked HUMAN-RUN):

- Convert every time to UTC and say so once ("All times UTC"); mixed zones reorder events and hide gaps.

### 4. Blame language: "failed to" (1x)

- **Severity:** medium
- **Object:** `line 15`
- **Finding id:** `postmortem.blame_language`

Evidence:

- Line 15: "The root cause was human error: the engineer failed to check the dashboard before deploying,"

Next steps (read-only unless marked HUMAN-RUN):

- Describe what happened and why it made sense at the time ("the dashboard did not show the queue depth, so the deploy continued"), not what a person failed to do.

### 5. Blame language: "human error" (1x)

- **Severity:** medium
- **Object:** `line 15`
- **Finding id:** `postmortem.blame_language`

Evidence:

- Line 15: "The root cause was human error: the engineer failed to check the dashboard before deploying,"

Next steps (read-only unless marked HUMAN-RUN):

- "Human error" is where the analysis starts: which tool, interface or process made the error easy and recovery hard?

### 6. Blame language: "careless" (1x)

- **Severity:** medium
- **Object:** `line 16`
- **Finding id:** `postmortem.blame_language`

Evidence:

- Line 16: "which was careless. It was simply a matter of looking at one graph. Bob's mistake caused the outage."

Next steps (read-only unless marked HUMAN-RUN):

- Remove the judgment; describe the action and the conditions that made it likely (time pressure, unclear runbook, missing guardrail).

### 7. Blame language: "forgot to" (1x)

- **Severity:** medium
- **Object:** `line 30`
- **Finding id:** `postmortem.blame_language`

Evidence:

- Line 30: "The team forgot to open an incident channel."

Next steps (read-only unless marked HUMAN-RUN):

- Ask what would have made the step hard to miss: a checklist item, an automated check, a safer default.

### 8. 2 of 3 action items lack an owner, priority or due date

- **Severity:** medium
- **Object:** `section Action items`
- **Finding id:** `postmortem.action_item_incomplete`

Evidence:

- Item 1 "Be more careful when deploying (owner: @bob)": no priority, due date
- Item 2 "Add an error-rate gate to the canary stage, P1": no owner, due date

Next steps (read-only unless marked HUMAN-RUN):

- Give every action item one owner (a person or team), a priority (P0-P3) and a due date, and link the tracking ticket; an item without an owner does not get done.

### 9. Impact is not quantified (no numbers or durations)

- **Severity:** medium
- **Object:** `section Impact`
- **Finding id:** `postmortem.unquantified_impact`

Evidence:

- Impact (line 9): "Some users could not check out for a while and many orders failed intermittently."
- Vague quantities: "intermittently", "many", "some"

Next steps (read-only unless marked HUMAN-RUN):

- State the impact with numbers: users or requests affected (count or %), start and end time and duration, error rate, error budget spent, and support tickets or revenue if known.

### 10. Sections with no content: Recovery

- **Severity:** low
- **Object:** `document`
- **Finding id:** `postmortem.empty_sections`

Evidence:

- Recovery (heading on line 32) has only placeholders or nothing

Next steps (read-only unless marked HUMAN-RUN):

- Fill in each section, or write "None" with a sentence on why.

### 11. Single "root cause" framing

- **Severity:** low
- **Object:** `line 13`
- **Finding id:** `postmortem.single_root_cause`

Evidence:

- Line 13: "## Root cause"
- Line 15: "The root cause was human error: the engineer failed to check the dashboard before deploying,"

Next steps (read-only unless marked HUMAN-RUN):

- List contributing factors instead: the trigger, the latent conditions that let it cause harm, and what slowed detection and recovery (references/contributing-factors.md).

### 12. Hindsight or minimizing word: "simply" (1x)

- **Severity:** low
- **Object:** `line 16`
- **Finding id:** `postmortem.hindsight_language`

Evidence:

- Line 16: "which was careless. It was simply a matter of looking at one graph. Bob's mistake caused the outage."

Next steps (read-only unless marked HUMAN-RUN):

- Delete "just", "simply" and "obviously": they imply the right action was easy to see at the time, which is hindsight.

### 13. Hindsight or minimizing word: "just" (1x)

- **Severity:** low
- **Object:** `line 22`
- **Finding id:** `postmortem.hindsight_language`

Evidence:

- Line 22: "- 11:20 UTC: the on-call engineer just rolled it back."

Next steps (read-only unless marked HUMAN-RUN):

- Delete "just", "simply" and "obviously": they imply the right action was easy to see at the time, which is hindsight.

### 14. Hindsight or minimizing word: "obviously" (1x)

- **Severity:** low
- **Object:** `line 7`
- **Finding id:** `postmortem.hindsight_language`

Evidence:

- Line 7: "Checkout was down because Bob deployed a bad build. Obviously the release should have been tested first."

Next steps (read-only unless marked HUMAN-RUN):

- Delete "just", "simply" and "obviously": they imply the right action was easy to see at the time, which is hindsight.

### 15. Hindsight or minimizing word: "should have" (1x)

- **Severity:** low
- **Object:** `line 7`
- **Finding id:** `postmortem.hindsight_language`

Evidence:

- Line 7: "Checkout was down because Bob deployed a bad build. Obviously the release should have been tested first."

Next steps (read-only unless marked HUMAN-RUN):

- Replace the counterfactual with what the system allowed: "the pipeline allowed a deploy without a canary" instead of "they should have used a canary".

### 16. 1 action item(s) rely on people being more careful

- **Severity:** low
- **Object:** `section Action items`
- **Finding id:** `postmortem.vague_action_item`

Evidence:

- "Be more careful when deploying (owner: @bob)"

Next steps (read-only unless marked HUMAN-RUN):

- Replace them with system changes people can verify: a guardrail, an automated check, an alert, a test, or a runbook step enforced by tooling.

### Notes

- Checked 45 lines (code blocks, inline code and HTML comments skipped); 8 of 10 template sections found; 3 action items.
- Heuristic checks: review each flagged line in context. The goal is a document that explains how the system let the incident happen, not who to blame.
