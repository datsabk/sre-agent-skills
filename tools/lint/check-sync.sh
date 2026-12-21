#!/usr/bin/env bash
# check-sync.sh [ROOT] - fail if a skill's copy of lib/_* differs from lib/.
set -euo pipefail
ROOT="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
status=0
for dir in "$ROOT"/skills/*/; do
  [ -d "${dir}scripts" ] || continue
  for f in "$ROOT"/lib/_*; do
    name=$(basename "$f")
    if ! cmp -s "$f" "${dir}scripts/$name"; then
      echo "${dir#"$ROOT"/}scripts/$name: differs from lib/$name (run: make sync)"
      status=1
    fi
  done
done
exit "$status"
