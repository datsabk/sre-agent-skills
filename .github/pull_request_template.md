## What this changes

## Why

## Checklist

- [ ] `make lint` and `make unit` pass locally
- [ ] Scripts reach the cluster only through `kro`/`collect*` and HTTP only through `http_get`
- [ ] Any state-changing command in Markdown is in a `# HUMAN-RUN` block with blast radius and rollback
- [ ] New or changed findings have fixtures and golden tests
- [ ] No employer-, customer- or cluster-specific names, hostnames or data (fixtures come from kind and are sanitized)
- [ ] `CHANGELOG.md` updated under "Unreleased"

## Eval summary (SKILL.md changes only)

<!-- Paste the with-skill vs baseline summary from `make eval`, or say why it does not apply. -->
