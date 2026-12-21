#!/usr/bin/env bash
# check-direct-calls.sh [ROOT] - skill scripts must reach kubectl only through
# kro and curl only through http_get (both defined in _ro.sh).
set -euo pipefail
ROOT="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
read -r -d '' PROG <<'AWK' || true
heredoc != "" {
  if ($0 ~ ("^[[:space:]]*" heredoc "[[:space:]]*$")) heredoc = ""
  next
}
{
  l = $0
  if (l ~ /^[[:space:]]*#/) next
  if (l ~ /<</) {
    t = l
    sub(/.*<<-?[[:space:]]*/, "", t)
    gsub(/["']/, "", t)
    sub(/[^A-Za-z0-9_].*$/, "", t)
    if (t != "") pending = t
  }
  if (l ~ /(^|[;&|(`]|\$\()[[:space:]]*(command[[:space:]]+|exec[[:space:]]+|builtin[[:space:]]+)?(kubectl|curl)([[:space:]]|$)/) {
    printf "%s:%d: calls kubectl/curl directly; use kro or http_get: %s\n", file, NR, l
    bad = 1
  }
  if (pending != "") { heredoc = pending; pending = "" }
}
END { exit bad }
AWK
status=0
for f in "$ROOT"/skills/*/scripts/*.sh; do
  [ -e "$f" ] || continue
  [ "$(basename "$f")" = "_ro.sh" ] && continue
  awk -v file="${f#"$ROOT"/}" "$PROG" "$f" || status=1
done
exit "$status"
