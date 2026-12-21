#!/usr/bin/env bash
# sweep.sh [REPO] - check every tracked and untracked (non-ignored) file, and all
# commit metadata, against the private denylist used by tools/dev/pre-push.
set -euo pipefail
REPO="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
DENYLIST="${SRE_AGENT_SKILLS_DENYLIST:-$HOME/.config/sre-agent-skills/denylist.txt}"
if [ ! -s "$DENYLIST" ]; then
  echo "sweep: no denylist at $DENYLIST" >&2
  exit 2
fi
patterns=$(mktemp)
trap 'rm -f "$patterns"' EXIT
grep -v -e '^[[:space:]]*#' -e '^[[:space:]]*$' "$DENYLIST" >"$patterns" || true
cd "$REPO"
status=0
while IFS= read -r f; do
  [ -f "$f" ] || continue
  if grep -n -i -w -F -f "$patterns" "$f" | sed "s#^#$f:#"; then status=1; fi
done < <(git ls-files -co --exclude-standard)
if git log --format='%H %an <%ae> %cn <%ce> %s %b' | grep -i -w -F -f "$patterns"; then status=1; fi
if [ "$status" = 0 ]; then echo "sweep: clean ($(git ls-files -co --exclude-standard | wc -l | tr -d ' ') files)"; fi
exit "$status"
