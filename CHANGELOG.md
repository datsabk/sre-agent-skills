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
- `k8s-pdb-drain-readiness` skill: READY / RISKY / BLOCKED drain verdict per node from PDBs with no
  disruptions allowed, overlapping PDBs, unmanaged pods, emptyDir and local PV data, single replicas,
  long grace periods and spare capacity on the other nodes.
- `k8s-pending-pod-scheduling` skill: parses FailedScheduling messages and cross-checks capacity,
  taints, selectors and affinity, PVCs and StorageClasses, topology spread, hostPorts, scheduling
  gates, preemption, cluster-autoscaler events and replicas that were never created (quota, LimitRange).
- `k8s-node-pressure` skill: NotReady/Unknown nodes, memory, disk and PID pressure, stale heartbeats,
  kubelet evictions by resource, node events, requests vs limits vs usage and kubelet version skew.
- `k8s-service-connectivity` skill: selectors that match no pods (with near-miss labels), backends
  that are not Ready, targetPort mismatches, EndpointSlice readiness, traffic policies, headless and
  ExternalName pitfalls, pending LoadBalancers, CoreDNS and NetworkPolicy evaluation.
- `k8s-rbac-audit` skill: cluster-admin and wildcard bindings, Secret readers, escalation verbs,
  pods/exec, token creation, nodes/proxy, anonymous and authenticated bindings, dangling bindings,
  privileged tokens in running pods, and "who can" answers without impersonation.
- `promql-cardinality-audit` skill: metrics and labels that dominate the TSDB, ID-like label values
  (UUIDs, hex IDs, IPs, emails, URL paths, timestamps), histogram bucket explosion, series churn and
  dominant jobs, with relabeling and limit proposals for a human to apply.
- `prometheus-alert-rule-review` skill: offline review of rule files and PrometheusRule resources
  (rate on gauges, counters without rate(), short range windows, histogram_quantile without le,
  missing for: and annotations, labels lost in aggregation, duplicates, naming) plus promtool checks.
- `slo-burn-rate-alerts` skill: recording rules and multi-window, multi-burn-rate page and ticket
  alerts from the SRE Workbook, checked with promtool, with error budget arithmetic.
- `blameless-postmortem` skill: one UTC timeline from Kubernetes events, Alertmanager alerts and a
  change log, and a lint for blame language, missing sections and incomplete action items.
- CI installs a checksum-verified `promtool` in the Linux unit jobs so its tests run there.

- `otel-collector-debugging` skill: static config review against a component support table generated from
  collector-contrib v0.167.0 metadata, and pipeline health from internal-telemetry rates and pod logs.

### Fixed

- `k8s-crashloop-triage` no longer shows kubectl's "unable to retrieve container logs" message as a log excerpt; it falls back to the current logs.
- The "fails during startup" note is no longer added to clean exits (exit code 0).
