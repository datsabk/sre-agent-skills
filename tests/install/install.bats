#!/usr/bin/env bats
# Tests for install.sh and the Claude Code plugin manifests.
bats_require_minimum_version 1.5.0

setup() {
  load ../helpers
  export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME"
}

inst() { run --separate-stderr "$TEST_BASH" "$REPO_ROOT/install.sh" "$@"; }

@test "--list shows every skill with its description" {
  inst --list
  [ "$status" -eq 0 ]
  [[ "$output" == *"k8s-crashloop-triage"* ]]
  [[ "$output" == *"k8s-oom-forensics"* ]]
}

@test "--all symlinks every skill into ~/.agents/skills and ~/.claude/skills" {
  inst --all
  [ "$status" -eq 0 ]
  for d in "$HOME/.agents/skills" "$HOME/.claude/skills"; do
    [ -L "$d/k8s-oom-forensics" ]
    [ "$(readlink "$d/k8s-oom-forensics")" = "$REPO_ROOT/skills/k8s-oom-forensics" ]
    [ -f "$d/k8s-crashloop-triage/SKILL.md" ]
  done
  inst --all
  [ "$status" -eq 0 ]
  [[ "$output" == *"already installed"* ]]
}

@test "--copy installs a marked copy with executable scripts" {
  inst --copy --target claude --skill k8s-oom-forensics
  [ "$status" -eq 0 ]
  d="$HOME/.claude/skills/k8s-oom-forensics"
  [ -d "$d" ] && [ ! -L "$d" ]
  [ -f "$d/.sre-agent-skills" ]
  [ -x "$d/scripts/oom-forensics.sh" ]
  [ ! -e "$HOME/.agents/skills/k8s-oom-forensics" ]
}

@test "an existing foreign directory is left alone without --force" {
  mkdir -p "$HOME/.claude/skills/k8s-oom-forensics"
  echo mine >"$HOME/.claude/skills/k8s-oom-forensics/SKILL.md"
  inst --target claude --skill k8s-oom-forensics
  [ "$status" -eq 1 ]
  [ "$(cat "$HOME/.claude/skills/k8s-oom-forensics/SKILL.md")" = "mine" ]
}

@test "--uninstall removes only what install.sh created" {
  inst --all
  mkdir -p "$HOME/.agents/skills/someone-elses-skill"
  inst --uninstall --all
  [ "$status" -eq 0 ]
  [ ! -e "$HOME/.agents/skills/k8s-oom-forensics" ]
  [ ! -e "$HOME/.claude/skills/k8s-crashloop-triage" ]
  [ -d "$HOME/.agents/skills/someone-elses-skill" ]
}

@test "--scope project installs under the project directory" {
  proj="$BATS_TEST_TMPDIR/proj"
  mkdir -p "$proj"
  inst --scope project --project-dir "$proj" --target agents --skill k8s-crashloop-triage
  [ "$status" -eq 0 ]
  [ -L "$proj/.agents/skills/k8s-crashloop-triage" ]
}

@test "unknown skills and missing arguments are usage errors" {
  inst --skill does-not-exist
  [ "$status" -eq 2 ]
  inst
  [ "$status" -eq 2 ]
}

@test "plugin manifests are valid and match the pack version" {
  version=$(sed -n 's/^RO_PACK_VERSION="\(.*\)"$/\1/p' "$REPO_ROOT/lib/_ro.sh")
  jq -e --arg v "$version" '.name == "sre-agent-skills" and .version == $v and .license == "Apache-2.0"' "$REPO_ROOT/.claude-plugin/plugin.json"
  jq -e --arg v "$version" '.name == "sre-agent-skills" and (.plugins | length) == 1 and .plugins[0].source == "./" and .plugins[0].version == $v' "$REPO_ROOT/.claude-plugin/marketplace.json"
  for md in "$REPO_ROOT"/skills/*/SKILL.md; do
    grep -q "^  version: \"$version\"$" "$md"
  done
}
