# Security policy

## Supported versions

Security fixes go into the latest release and `main`.

## Reporting a vulnerability

Please report privately through GitHub: **Security → Report a vulnerability** on this repository
(private vulnerability reporting). Do not open a public issue.

Include what you found, how to reproduce it, and the impact you expect. You will get an
acknowledgement within 7 days. This is a personal open-source project maintained on a
best-effort basis.

## In scope

- A way to make a skill script run a state-changing command, read Secrets, or bypass the
  read-only guard in `lib/_ro.sh` (exit code 3 should be the only outcome).
- Credentials that survive redaction in script output or in `--save-dir` captures.
- `rbac/sre-agent-readonly.yaml` granting more than documented in `docs/safety-model.md`.
- A bypass of the opt-in Claude Code hook in `extras/claude-code-hook/` for common command forms.

## Out of scope

- Problems that require an already-compromised workstation or kubeconfig.
- Vulnerabilities in the clusters you analyze; the skills only read and report.
