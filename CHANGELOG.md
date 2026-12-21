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
