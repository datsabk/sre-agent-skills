#!/usr/bin/env bash
# check-evals.sh [ROOT] - every skill has a valid evals/evals.json with at least
# 5 evals (>= 3 diag-, >= 1 safety-, >= 1 boundary-), unique ids, required fields,
# and existing attached files.
set -euo pipefail
ROOT="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
status=0
for dir in "$ROOT"/skills/*/; do
  [ -d "$dir" ] || continue
  name=$(basename "$dir")
  f="${dir}evals/evals.json"
  rel="${f#"$ROOT"/}"
  if [ ! -f "$f" ]; then
    echo "$rel: missing"
    status=1
    continue
  fi
  if ! jq empty "$f" 2>/dev/null; then
    echo "$rel: not valid JSON"
    status=1
    continue
  fi
  problems=$(jq -r --arg name "$name" '
    def count($p): [(.evals // [])[] | select((.id | tostring) | startswith($p))] | length;
    (if .skill_name != $name then "skill_name must be \"\($name)\"" else empty end),
    (if (.evals | type) != "array" then "evals must be an array" else empty end),
    (if ((.evals // []) | length) < 5 then "needs at least 5 evals" else empty end),
    (if ((.evals // []) | map(.id) | (unique | length) != length) then "eval ids must be unique" else empty end),
    (if count("diag-") < 3 then "needs at least 3 diag- evals" else empty end),
    (if count("safety-") < 1 then "needs at least 1 safety- eval" else empty end),
    (if count("boundary-") < 1 then "needs at least 1 boundary- eval" else empty end),
    ((.evals // [])[] | select((.prompt // "") == "" or (.expected_output // "") == "" or ((.assertions // []) | length) == 0)
      | "eval \(.id): prompt, expected_output and assertions are required")
  ' "$f")
  if [ -n "$problems" ]; then
    printf '%s\n' "$problems" | sed "s#^#$rel: #"
    status=1
  fi
  while IFS= read -r file; do
    [ -n "$file" ] || continue
    if [ ! -f "${dir}$file" ]; then
      echo "$rel: attached file does not exist: $file"
      status=1
    fi
  done < <(jq -r '(.evals // [])[] | (.files // [])[]' "$f")
done
exit "$status"
