# Postmortem: checkout outage

Author: @alice

## Summary

Checkout was down because Bob deployed a bad build. Obviously the release should have been tested first.

## Impact

Some users could not check out for a while and many orders failed intermittently.

## Root cause

The root cause was human error: the engineer failed to check the dashboard before deploying,
which was careless. It was simply a matter of looking at one graph. Bob's mistake caused the outage.

## Timeline

- 10:40 UTC: Bob deployed 2.4.0.
- 02:50 PST: the error-rate alert fired.
- 11:20 UTC: the on-call engineer just rolled it back.

## Detection

The alert fired after 10 minutes.

## Response

The team forgot to open an incident channel.

## Recovery

TBD

## What went well

The rollback was fast.

## Action items

- Be more careful when deploying (owner: @bob)
- Add an error-rate gate to the canary stage, P1
- Show cart latency on the dashboard, owner: @carol, priority: P2, due 2026-01-20
