#!/usr/bin/env bats
# Tests for the local confidentiality guards: tools/dev/pre-push and tools/dev/sweep.sh
bats_require_minimum_version 1.5.0

setup() {
  load ../helpers
  R="$BATS_TEST_TMPDIR/repo"
  mkdir -p "$R"
  git -C "$R" init -q -b main
  git -C "$R" config user.name "Test"
  git -C "$R" config user.email "test@example.com"
  echo "hello world" >"$R/a.txt"
  git -C "$R" add a.txt
  git -C "$R" commit -q -m "first"
  printf '# comment\nzanzibarcorp\n' >"$BATS_TEST_TMPDIR/denylist.txt"
  export SRE_AGENT_SKILLS_DENYLIST="$BATS_TEST_TMPDIR/denylist.txt"
}

prepush() {
  local sha
  sha=$(git -C "$R" rev-parse HEAD)
  run --separate-stderr bash -c 'cd "$1" && printf "refs/heads/main %s refs/heads/main 0000000000000000000000000000000000000000\n" "$2" | "$3"' _ "$R" "$sha" "$REPO_ROOT/tools/dev/pre-push"
}

@test "pre-push allows a clean push" {
  prepush
  [ "$status" -eq 0 ]
}

@test "pre-push blocks a denylisted term in a diff, case-insensitively" {
  echo "talking about ZanzibarCorp internals" >"$R/b.txt"
  git -C "$R" add b.txt
  git -C "$R" commit -q -m "second"
  prepush
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"blocked"* ]]
}

@test "pre-push blocks a denylisted term in the author email" {
  git -C "$R" -c user.email="me@zanzibarcorp.example" commit -q --allow-empty -m "empty"
  prepush
  [ "$status" -eq 1 ]
}

@test "pre-push skips with a warning when no denylist exists" {
  export SRE_AGENT_SKILLS_DENYLIST="$BATS_TEST_TMPDIR/missing.txt"
  prepush
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"skipping"* ]]
}

@test "sweep finds a denylisted term in an untracked file" {
  run --separate-stderr bash "$REPO_ROOT/tools/dev/sweep.sh" "$R"
  [ "$status" -eq 0 ]
  echo "zanzibarcorp" >"$R/new.txt"
  run --separate-stderr bash "$REPO_ROOT/tools/dev/sweep.sh" "$R"
  [ "$status" -eq 1 ]
  [[ "$output" == *"new.txt"* ]]
}
