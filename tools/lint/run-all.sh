#!/usr/bin/env bash
# run-all.sh - every static check. Set REQUIRE_ALL_TOOLS=1 (as CI does) to fail
# when an optional tool (shellcheck, shfmt, yq, yamllint) is missing; locally
# missing tools are skipped with a warning.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT" || exit 2
LINT_BASH="${LINT_BASH:-bash}"
fail=0

CURRENT_STEP=""
FAILED_STEPS=""
mark_fail() {
  fail=1
  FAILED_STEPS="${FAILED_STEPS}${FAILED_STEPS:+, }${CURRENT_STEP}"
}
step() {
  CURRENT_STEP="$1"
  printf '\n==> %s\n' "$1"
}
# run_check CMD... -> run a check; on failure mark the lint as failed and, in
# GitHub Actions, emit an error annotation with the step name and output.
run_check() {
  local out rc=0
  out=$("$@" 2>&1) || rc=$?
  [ -z "$out" ] || printf '%s\n' "$out"
  if [ "$rc" -ne 0 ]; then
    mark_fail
    if [ "${GITHUB_ACTIONS:-}" = true ]; then
      printf '::error title=lint: %s::%s\n' "$CURRENT_STEP" \
        "$(printf '%s\n' "$out" | head -n 40 | sed 's/%/%25/g' | awk '{printf "%s%%0A", $0}')"
    fi
  fi
}
have() {
  if command -v "$1" >/dev/null 2>&1; then return 0; fi
  if [ "${REQUIRE_ALL_TOOLS:-0}" = 1 ]; then
    echo "missing required tool: $1"
    mark_fail
  else
    echo "skipped: $1 is not installed"
  fi
  return 1
}

SH_FILES=$(find lib skills tools tests install.sh -type f \( -name '*.sh' -o -name '*.bash' -o -name 'pre-push' \) 2>/dev/null | sort)

step "bash -n ($LINT_BASH)"
for f in $SH_FILES; do run_check "$LINT_BASH" -n "$f"; done

step "shellcheck"
# shellcheck disable=SC2086
if have shellcheck; then run_check shellcheck -x $SH_FILES; fi

step "shfmt"
# shellcheck disable=SC2086
if have shfmt; then run_check shfmt -d -i 2 -ci $SH_FILES; fi

step "jq modules compile"
for f in lib/_*.jq; do
  run_check jq -n -L lib "include \"$(basename "$f" .jq)\"; empty"
done

step "JSON files are valid"
while IFS= read -r f; do
  jq empty "$f" 2>/dev/null || {
    echo "invalid JSON: $f"
    mark_fail
  }
done < <(find skills tests .claude-plugin -type f -name '*.json' 2>/dev/null | sort)

step "synced lib copies"
run_check tools/lint/check-sync.sh
step "no direct kubectl/curl calls"
run_check tools/lint/check-direct-calls.sh
step "HUMAN-RUN blocks"
run_check tools/lint/check-human-run.sh
step "evals"
run_check tools/lint/check-evals.sh
step "SKILL.md"
if have yq; then run_check tools/lint/check-skill-md.sh; fi

step "yamllint"
if have yamllint && ! grep -qE "^yamllint [0-9]" <<<"$(yamllint --version 2>/dev/null)"; then
  echo "skipped: the yamllint on PATH is not the Python yamllint (pip install yamllint)"
  if [ "${REQUIRE_ALL_TOOLS:-0}" = 1 ]; then mark_fail; fi
elif command -v yamllint >/dev/null 2>&1; then
  targets=$(find .github scenarios rbac -type f \( -name '*.yml' -o -name '*.yaml' \) 2>/dev/null | sort)
  # shellcheck disable=SC2086
  if [ -n "$targets" ]; then run_check yamllint -s $targets; fi
fi

if [ "$fail" -ne 0 ]; then
  printf '\nlint: FAILED (%s)\n' "$FAILED_STEPS"
  if [ "${GITHUB_ACTIONS:-}" = true ]; then
    printf '::error title=lint failed::failed steps: %s\n' "$FAILED_STEPS"
  fi
  exit 1
fi
printf '\nlint: OK\n'
