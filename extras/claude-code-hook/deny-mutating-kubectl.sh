#!/usr/bin/env bash
# deny-mutating-kubectl.sh - opt-in Claude Code PreToolUse hook that blocks
# Bash tool calls which change cluster state (kubectl/helm). Part of
# sre-agent-skills (Apache-2.0). Reads the hook event JSON on stdin.
# Exit 2 blocks the call and shows stderr to the agent; exit 0 allows it.
set -euo pipefail

if ! command -v jq >/dev/null 2>&1; then
  echo "deny-mutating-kubectl: jq is not installed, so this hook is inactive" >&2
  exit 1
fi

cmd=$(jq -r '.tool_input.command // empty')
[ -n "$cmd" ] || exit 0

# Check each segment of a pipeline or command list separately.
if printf '%s\n' "$cmd" | tr ';&|' '\n\n\n' | awk '
  /(^|[[:space:]])kubectl([[:space:]]|$)/ && !/auth[[:space:]]+can-i/ {
    if ($0 ~ /(^|[[:space:]])(apply|create|replace|patch|edit|delete|label|annotate|scale|autoscale|set|drain|cordon|uncordon|taint|exec|cp|debug|run|port-forward|expose|certificate|attach)([[:space:]]|$)/) bad = 1
    if ($0 ~ /rollout[[:space:]]+(restart|undo|pause|resume)/) bad = 1
  }
  /(^|[[:space:]])helm[[:space:]]+(install|upgrade|uninstall|rollback|delete)([[:space:]]|$)/ { bad = 1 }
  END { exit (bad ? 0 : 1) }'; then
  echo "Blocked by sre-agent-skills: this command changes cluster state. Propose it to the user in a # HUMAN-RUN block (with blast radius and rollback) instead of running it." >&2
  exit 2
fi
exit 0
