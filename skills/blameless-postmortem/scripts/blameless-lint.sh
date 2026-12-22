#!/usr/bin/env bash
# blameless-lint.sh - check a postmortem draft for blame language, hindsight
# bias, missing template sections, unquantified impact, incomplete action
# items, single-root-cause framing and mixed timezones. Read-only.
# Part of sre-agent-skills (Apache-2.0); see ../SKILL.md.
set -euo pipefail
RO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RO_TOOL="blameless-lint"
# shellcheck source=_ro.sh
. "$RO_DIR/_ro.sh"
RO_NEEDS_KUBECTL=0

usage() {
  cat <<'EOF'
Usage: blameless-lint.sh POSTMORTEM.md [options]

Flags blame language ("should have", "failed to", "careless", "human error"),
hindsight words ("obviously", "simply", "just"), a person named as the cause,
missing or empty template sections, unquantified impact, action items without
an owner, priority or due date, single-"root cause" framing and mixed
timezones. Credentials in the draft are redacted before analysis. Read-only.

Options:
      --json           Print the machine-readable report
      --from-dir DIR   Analyze a saved capture (postmortem.json) instead of a file
      --save-dir DIR   Also save the (redacted) draft as DIR/postmortem.json
  -h, --help           Show this help

Exit codes: 0 no problems, 1 problems found, 2 usage error, 3 refused by the
read-only guard.
EOF
}

ro_parse_common "$@"
FILE=""
set -- ${RO_REST[@]+"${RO_REST[@]}"}
while [ $# -gt 0 ]; do
  case "$1" in
    -*) ro_usage_error "unknown option: $1" ;;
    *)
      [ -z "$FILE" ] || ro_usage_error "give exactly one postmortem file"
      FILE="$1"
      shift
      ;;
  esac
done
if [ -n "$RO_NS" ] || [ "$RO_ALL_NS" = 1 ] || [ -n "$RO_CONTEXT" ]; then
  ro_usage_error "-n, -A and --context do not apply: this script reads a file"
fi
if [ -n "$RO_FROM_DIR" ]; then
  [ -z "$FILE" ] || ro_usage_error "--from-dir replays postmortem.json; do not also give a file"
else
  [ -n "$FILE" ] || ro_usage_error "give the postmortem file to check"
  if [ ! -f "$FILE" ] || [ ! -r "$FILE" ]; then ro_die 2 "cannot read input file: $FILE"; fi
fi
ro_init

if [ -n "$RO_FROM_DIR" ]; then
  collect_text postmortem ignored
  RO_SCOPE="postmortem (saved capture)"
else
  redact <"$FILE" >"$RO_WORK/.draft.md"
  collect_text postmortem "$RO_WORK/.draft.md"
  RO_SCOPE="postmortem ${FILE##*/}"
fi

ro_report "$RO_DIR/blameless-lint.jq"
