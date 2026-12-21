#!/usr/bin/env bash
# check-human-run.sh [ROOT] - a fenced code block in skill Markdown that contains
# a mutating command must start with "# HUMAN-RUN" and be followed, before the
# next heading, by "Blast radius:" and "Rollback:" lines.
set -euo pipefail
ROOT="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
read -r -d '' PROG <<'AWK' || true
function mutating(s) {
  if (s ~ /kubectl/ && s !~ /auth[[:space:]]+can-i/) {
    if (s ~ /(^|[[:space:]])(apply|create|replace|patch|edit|delete|label|annotate|scale|autoscale|set|drain|cordon|uncordon|taint|exec|cp|debug|run|port-forward|expose|certificate)([[:space:]]|$)/) return 1
    if (s ~ /rollout[[:space:]]+(restart|undo|pause|resume)/) return 1
  }
  if (s ~ /helm[[:space:]]+(install|upgrade|uninstall|rollback|delete)/) return 1
  if (s ~ /curl/ && s ~ /(-X[[:space:]]*|--request[[:space:]]+)(POST|PUT|PATCH|DELETE)/) return 1
  if (s ~ /curl/ && s ~ /[[:space:]](-d|--data[a-z-]*)([[:space:]]|=)/) return 1
  return 0
}
{ line[NR] = $0 }
END {
  bad = 0; infence = 0
  for (i = 1; i <= NR; i++) {
    l = line[i]
    if (l ~ /^[[:space:]]*(```|~~~)/) {
      if (!infence) { infence = 1; start = i; first = ""; seen = 0; mut = 0; continue }
      infence = 0
      if (!mut) continue
      if (first !~ /^[[:space:]]*# HUMAN-RUN/) {
        printf "%s:%d: code block runs a mutating command but does not start with \"# HUMAN-RUN\"\n", file, start
        bad = 1
        continue
      }
      br = 0; rb = 0
      for (j = i + 1; j <= NR; j++) {
        if (line[j] ~ /^#/) break
        if (line[j] ~ /Blast radius:/) br = 1
        if (line[j] ~ /Rollback:/) rb = 1
      }
      if (!br || !rb) {
        printf "%s:%d: HUMAN-RUN block must be followed by \"Blast radius:\" and \"Rollback:\" lines\n", file, start
        bad = 1
      }
      continue
    }
    if (infence) {
      if (!seen && l !~ /^[[:space:]]*$/) { first = l; seen = 1 }
      if (mutating(l)) mut = 1
    }
  }
  exit bad
}
AWK
status=0
while IFS= read -r f; do
  awk -v file="${f#"$ROOT"/}" "$PROG" "$f" || status=1
done < <(find "$ROOT/skills" -type f -name '*.md' 2>/dev/null | sort)
exit "$status"
