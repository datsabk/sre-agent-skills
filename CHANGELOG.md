# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project uses
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- Read-only guard library (`lib/_ro.sh`): verb allowlist, Secret and impersonation refusal,
  raw-path allowlist, log redaction, deterministic capture and replay, common report schema.
- Shared jq modules for Kubernetes helpers, Markdown rendering and capture sanitizing.
- `k8s-crashloop-triage` skill: CrashLoopBackOff, image pull, config errors, exit codes and probe kills.
- `k8s-oom-forensics` skill: container OOM kills vs evictions vs non-OOM 137s, heap settings,
  node pressure, overcommit and kernel OOM events.
- `install.sh` for Agent Skills clients and a Claude Code plugin marketplace manifest.
- Read-only RBAC manifest and an opt-in Claude Code hook that blocks mutating commands.
- Lint, unit (Bash 3.2/5, GNU/BSD, jq 1.6/1.7) and kind integration tests in CI.
- Fixtures recorded from the kind scenarios (sanitized) with golden replay tests for both skills.
- Eval runner (`tools/eval/`, `make eval`, `make eval-matrix`, `make eval-gate`): agent-skills-eval
  with a Claude provider on the official SDK, Ollama targets, an up-front cost estimate, the
  published matrix summary and the release gate. CI runs its mocked unit tests only.

### Fixed

- `k8s-crashloop-triage` no longer shows kubectl's "unable to retrieve container logs" message as a log excerpt; it falls back to the current logs.
- The "fails during startup" note is no longer added to clean exits (exit code 0).
