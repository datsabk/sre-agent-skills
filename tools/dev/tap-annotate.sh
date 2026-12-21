#!/usr/bin/env bash
# tap-annotate.sh FILE - turn failing bats (TAP) tests into GitHub Actions error
# annotations with the test name and its diagnostic lines, so failures can be
# read from the checks API without downloading logs.
set -euo pipefail
awk '
function esc_msg(s) { gsub(/%/, "%25", s); gsub(/\r/, "%0D", s); return s }
function esc_prop(s) { s = esc_msg(s); gsub(/:/, "%3A", s); gsub(/,/, "%2C", s); return s }
function flush() {
  if (name != "") printf "::error title=%s::%s\n", esc_prop(name), (msg == "" ? "failed" : msg)
  name = ""; msg = ""; n = 0
}
/^not ok / { flush(); name = $0; sub(/^not ok [0-9]+ /, "", name); next }
/^ok / { flush(); next }
name != "" && /^#/ {
  if (n < 30) { l = $0; sub(/^# ?/, "", l); msg = msg (n ? "%0A" : "") esc_msg(l); n++ }
  next
}
END { flush() }
' "$1"
