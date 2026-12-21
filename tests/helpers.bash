# Shared bats helpers. In a test file: `setup() { load ../helpers; }`.
# shellcheck shell=bash

REPO_ROOT="$(cd "$(dirname "${BATS_TEST_FILENAME}")/../.." && pwd)"
TEST_BASH="${TEST_BASH:-bash}"

# run_skill SKILL SCRIPT ARGS... -> runs skills/SKILL/scripts/SCRIPT with $TEST_BASH.
# stdout lands in $output and stderr in $stderr.
run_skill() {
  local skill="$1" script="$2"
  shift 2
  run --separate-stderr "$TEST_BASH" "$REPO_ROOT/skills/$skill/scripts/$script" "$@"
}

# fixture SKILL NAME -> path of tests/SKILL/fixtures/NAME
fixture() {
  printf '%s/tests/%s/fixtures/%s' "$REPO_ROOT" "$1" "$2"
}

# assert_finding JSON ID [SEVERITY]
assert_finding() {
  local json="$1" id="$2" sev="${3:-}"
  if ! printf '%s' "$json" | jq -e --arg id "$id" --arg sev "$sev" \
    '[.findings[] | select(.id == $id and ($sev == "" or .severity == $sev))] | length > 0' >/dev/null; then
    echo "expected finding id=$id severity=${sev:-any}; got:" >&2
    printf '%s' "$json" | jq -c '[.findings[] | {id, severity, object}]' >&2
    return 1
  fi
}

# refute_finding JSON ID
refute_finding() {
  local json="$1" id="$2"
  if printf '%s' "$json" | jq -e --arg id "$id" '[.findings[] | select(.id == $id)] | length > 0' >/dev/null; then
    echo "unexpected finding id=$id" >&2
    return 1
  fi
}

# assert_golden ACTUAL SKILL NAME -> compare with tests/SKILL/golden/NAME.
# Set UPDATE_GOLDEN=1 to (re)write the golden file after reviewing the output.
assert_golden() {
  local actual="$1" skill="$2" name="$3"
  local file="$REPO_ROOT/tests/$skill/golden/$name"
  if [ "${UPDATE_GOLDEN:-0}" = 1 ]; then
    mkdir -p "$(dirname "$file")"
    printf '%s\n' "$actual" >"$file"
    return 0
  fi
  if [ ! -f "$file" ]; then
    echo "missing golden file $file (review output, then run with UPDATE_GOLDEN=1)" >&2
    return 1
  fi
  diff -u "$file" <(printf '%s\n' "$actual") >&2
}
