#!/usr/bin/env bash
# record.sh - re-record fixtures from the scenarios. For every
# scenarios/<skill>/record.args line "<fixture-name> <script> <args...>", runs
# skills/<skill>/scripts/<script> <args...> --save-dir and writes
# tests/<skill>/fixtures/recorded-<fixture-name>/. Run after
# tests/integration/setup-cluster.sh (the record-fixtures workflow does both).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../../tests/integration/integration_helpers.bash
. "$ROOT/tests/integration/integration_helpers.bash"

wait_for_scenarios

for args_file in "$ROOT"/scenarios/*/record.args; do
  [ -e "$args_file" ] || continue
  skill=$(basename "$(dirname "$args_file")")
  while read -r fixture script rest; do
    case "$fixture" in '' | '#'*) continue ;; esac
    case "$fixture" in
      *[!a-z0-9-]*)
        echo "invalid fixture name '$fixture' in $args_file" >&2
        exit 2
        ;;
    esac
    dir="$ROOT/tests/$skill/fixtures/recorded-$fixture"
    rm -rf "$dir"
    # shellcheck disable=SC2086 # args are word-split on purpose
    bash "$ROOT/skills/$skill/scripts/$script" $rest --save-dir "$dir" --json >/dev/null || true
    echo "recorded $dir"
  done <"$args_file"
done
