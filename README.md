# sre-agent-skills

**Read-only, tested Agent Skills for Kubernetes and observability troubleshooting.**
Works with Claude Code, Codex, Cursor, OpenCode and any client that supports the open
[Agent Skills](https://agentskills.io) format.

[![ci](https://github.com/datsabk/sre-agent-skills/actions/workflows/ci.yml/badge.svg)](https://github.com/datsabk/sre-agent-skills/actions/workflows/ci.yml)
[![OpenSSF Scorecard](https://api.scorecard.dev/projects/github.com/datsabk/sre-agent-skills/badge)](https://scorecard.dev/viewer/?uri=github.com/datsabk/sre-agent-skills)
[![License: Apache-2.0](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](LICENSE)

Ask an AI agent why a pod is crash-looping and you often get a confident guess, a `kubectl`
flag that does not exist, or a suggestion to "just delete the pod". This project gives agents
what an experienced SRE would bring instead:

- **Deterministic diagnostic scripts** that collect the right evidence with read-only `kubectl`
  and turn it into specific findings, such as "exit 137 after 12 liveness probe failures, not an OOM kill".
- **Focused instructions** (`SKILL.md`) that tell the agent how to read those findings, what to
  check next, and how to present a fix.
- **A four-layer safety model**, so the agent never changes your cluster. Fixes come back to you
  as `# HUMAN-RUN` proposals with blast radius and rollback.
- **Evidence that it works**: golden tests on recorded fixtures, live tests on a kind cluster, and
  evals that compare agent answers with and without each skill.

## Skills

| Skill | Answers | Status |
|---|---|---|
| [`k8s-crashloop-triage`](skills/k8s-crashloop-triage/SKILL.md) | Why does this pod crash-loop, restart or never start? | Available |
| [`k8s-oom-forensics`](skills/k8s-oom-forensics/SKILL.md) | Container OOM kill, memory eviction, or not memory at all? | Available |
| [`k8s-pdb-drain-readiness`](skills/k8s-pdb-drain-readiness/SKILL.md) | Will draining this node block, or cause an outage? | Available |
| [`k8s-pending-pod-scheduling`](skills/k8s-pending-pod-scheduling/SKILL.md) | Why is this pod stuck in Pending? | Available |
| [`k8s-node-pressure`](skills/k8s-node-pressure/SKILL.md) | Why is this node NotReady or under pressure? | Available |
| [`k8s-service-connectivity`](skills/k8s-service-connectivity/SKILL.md) | Why can't traffic reach this Service? | Available |
| [`k8s-rbac-audit`](skills/k8s-rbac-audit/SKILL.md) | Who is over-privileged, and who can do X? | Available |
| [`promql-cardinality-audit`](skills/promql-cardinality-audit/SKILL.md) | Which metrics and labels are blowing up Prometheus? | Available |
| [`prometheus-alert-rule-review`](skills/prometheus-alert-rule-review/SKILL.md) | Which alert rules are fragile, noisy or wrong? | Available |
| [`slo-burn-rate-alerts`](skills/slo-burn-rate-alerts/SKILL.md) | Generate multi-window, multi-burn-rate SLO alerts | Available |
| [`otel-collector-debugging`](skills/otel-collector-debugging/SKILL.md) | Why is the OpenTelemetry Collector dropping data? | Available |
| [`blameless-postmortem`](skills/blameless-postmortem/SKILL.md) | Build the incident timeline and keep the write-up blameless | Available |

## Install

**Claude Code**

```text
/plugin marketplace add datsabk/sre-agent-skills
/plugin install sre-agent-skills@sre-agent-skills
```

**Codex, Cursor, OpenCode, Gemini CLI, GitHub Copilot and other Agent Skills clients**

```bash
git clone https://github.com/datsabk/sre-agent-skills.git
cd sre-agent-skills
./install.sh --all     # symlinks into ~/.agents/skills and ~/.claude/skills
```

See [docs/install.md](docs/install.md) for project-scoped installs, copies and uninstalling.

**Requirements:** bash 3.2+ (macOS or Linux), jq 1.6+, and kubectl configured for your cluster.
metrics-server improves the memory analysis. Nothing else: no Python, no Node.js, no network calls
except to your cluster.

## What a run looks like

The agent runs the bundled script, reads the report, and answers from the evidence:

```text
$ scripts/crashloop-triage.sh -n shop
## CrashLoop triage

Context: `kind-sre-agent-skills` · Scope: namespace shop

**1 problem(s) found.**

### 1. Shell cannot find the container command (exit 127)

Evidence:
- State: waiting (CrashLoopBackOff), restarts: 5
- Ran for 0s before exiting (fails during startup)
- Command: sh -c start-server --port 8080

Log excerpt (redacted):
    sh: start-server: not found
```

Every script also has `--json` for machine-readable output, `--from-dir` to analyze a saved
capture, and `--save-dir` to save a sanitized capture you can attach to a bug report.

## Safety model

| Layer | What it does |
|---|---|
| 1. Script guard | Scripts reach the cluster only through a wrapper that allows read-only verbs, refuses Secrets, impersonation and watches, and redacts credentials from logs. Anything else exits with code 3. |
| 2. Lint | CI fails if a script calls `kubectl`/`curl` directly, or if documentation shows a state-changing command outside a `# HUMAN-RUN` block with blast radius and rollback. |
| 3. Agent permissions | `allowed-tools` pre-approves only the skill's script and read-only verbs. An [opt-in hook](extras/claude-code-hook/) blocks mutating commands in Claude Code. |
| 4. Credentials | [`rbac/sre-agent-readonly.yaml`](rbac/sre-agent-readonly.yaml) gives the agent an identity that cannot write, exec, proxy or read Secrets, even if every other layer is bypassed. |

Details and setup: [docs/safety-model.md](docs/safety-model.md).

## How it is tested

| Tier | What | Where |
|---|---|---|
| Static | shellcheck, shfmt, Bash 3.2 syntax, Agent Skills spec validation, safety lint, gitleaks | every PR |
| Unit | Golden tests: every script replays committed fixtures on Bash 5 and 3.2, GNU and BSD, jq 1.6 and 1.7 | every PR |
| Integration | A 3-node kind cluster reproduces each failure; scripts run live, including under the read-only identity | every PR |
| Evals | [agent-skills-eval](https://github.com/darkrishabh/agent-skills-eval) compares answers with and without each skill across several models ([how to run them](docs/evals.md)) | before each release |

<!-- EVAL-MATRIX:START -->
Eval results will be published here with the first release.
<!-- EVAL-MATRIX:END -->

## Contributing

Bug reports with a `--save-dir` capture, new fixtures and new skills are all welcome. Start with
[CONTRIBUTING.md](CONTRIBUTING.md) and [docs/skill-authoring.md](docs/skill-authoring.md).
Please follow the [Code of Conduct](CODE_OF_CONDUCT.md), and report security issues privately as
described in [SECURITY.md](SECURITY.md).

## License

[Apache License 2.0](LICENSE).
