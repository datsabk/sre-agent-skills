#!/usr/bin/env bash
# record.sh - re-record fixtures from the kind scenarios into
# tests/<skill>/fixtures/recorded-namespace/. Run after
# tests/integration/setup-cluster.sh (the record-fixtures workflow does both).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../../tests/integration/integration_helpers.bash
. "$ROOT/tests/integration/integration_helpers.bash"

wait_for_scenarios

record() {
  local skill="$1" script="$2"
  shift 2
  local dir="$ROOT/tests/$skill/fixtures/recorded-namespace"
  case "$dir" in */fixtures/recorded-*) ;; *) exit 2 ;; esac
  rm -rf "$dir"
  bash "$ROOT/skills/$skill/scripts/$script" "$@" --save-dir "$dir" --json >/dev/null || true
  echo "recorded $dir"
}

record k8s-crashloop-triage crashloop-triage.sh -n sre-crashloop
record k8s-oom-forensics oom-forensics.sh -n sre-oom
