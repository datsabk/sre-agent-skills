#!/usr/bin/env bash
# install.sh - install sre-agent-skills into Agent Skills clients (Claude Code,
# Codex, Cursor, OpenCode, Gemini CLI, GitHub Copilot and others).
# Apache-2.0. https://github.com/datsabk/sre-agent-skills
set -euo pipefail
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MARKER=".sre-agent-skills"

usage() {
  cat <<'EOF'
Usage: ./install.sh (--all | --skill NAME [--skill NAME...]) [options]
       ./install.sh --list

Links (default) or copies skills into the directories Agent Skills clients scan:
  agents   ~/.agents/skills   cross-client: Codex, Cursor, OpenCode, Gemini CLI, Copilot, ...
  claude   ~/.claude/skills   Claude Code

Options:
  --all               Install every skill
  --skill NAME        Install one skill (repeatable)
  --target T          agents | claude | both (default: both)
  --scope S           user (default) or project (.agents/skills, .claude/skills in the project)
  --project-dir DIR   Project root for --scope project (default: current directory)
  --copy              Copy instead of symlink (copies do not update on git pull)
  --force             Replace an existing skill directory with the same name
  --uninstall         Remove skills that this script installed
  --list              List the available skills
  -h, --help          Show this help
EOF
}

die() {
  printf 'install.sh: %s\n' "$*" >&2
  exit 2
}

ALL=0 TARGET=both SCOPE=user PROJECT_DIR="$PWD" MODE=link FORCE=0 ACTION=install LIST=0
SKILLS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --all) ALL=1 ;;
    --skill)
      [ $# -ge 2 ] || die "--skill requires a name"
      SKILLS+=("$2")
      shift
      ;;
    --target)
      [ $# -ge 2 ] || die "--target requires a value"
      TARGET="$2"
      shift
      ;;
    --scope)
      [ $# -ge 2 ] || die "--scope requires a value"
      SCOPE="$2"
      shift
      ;;
    --project-dir)
      [ $# -ge 2 ] || die "--project-dir requires a value"
      PROJECT_DIR="$2"
      shift
      ;;
    --copy) MODE=copy ;;
    --force) FORCE=1 ;;
    --uninstall) ACTION=uninstall ;;
    --list) LIST=1 ;;
    -h | --help)
      usage
      exit 0
      ;;
    *) die "unknown option: $1 (see --help)" ;;
  esac
  shift
done

available() {
  local d
  for d in "$REPO_DIR"/skills/*/; do
    [ -f "${d}SKILL.md" ] && basename "$d"
  done
}

if [ "$LIST" = 1 ]; then
  while IFS= read -r s; do
    desc=$(awk '/^description:/ {f = 1; next} f && /^[a-z-]+:/ {exit} f {gsub(/^[[:space:]]+/, ""); printf "%s ", $0}' "$REPO_DIR/skills/$s/SKILL.md" | cut -c1-110)
    printf '%-28s %s\n' "$s" "$desc"
  done < <(available)
  exit 0
fi

if [ "$ALL" = 1 ]; then
  while IFS= read -r s; do SKILLS+=("$s"); done < <(available)
fi
[ ${#SKILLS[@]} -gt 0 ] || die "nothing to do: pass --all or --skill NAME (see --help)"
for s in "${SKILLS[@]}"; do
  [ -f "$REPO_DIR/skills/$s/SKILL.md" ] || die "unknown skill: $s (see --list)"
done

case "$SCOPE" in
  user) base="$HOME" ;;
  project) base="$PROJECT_DIR" ;;
  *) die "--scope must be user or project" ;;
esac
case "$TARGET" in
  agents) DESTS=("$base/.agents/skills") ;;
  claude) DESTS=("$base/.claude/skills") ;;
  both) DESTS=("$base/.agents/skills" "$base/.claude/skills") ;;
  *) die "--target must be agents, claude or both" ;;
esac

status=0

install_one() {
  local dest="$1" skill="$2"
  local src="$REPO_DIR/skills/$skill" dst="$dest/$skill"
  mkdir -p "$dest"
  if [ -L "$dst" ]; then
    if [ "$(readlink "$dst")" = "$src" ] && [ "$MODE" = link ]; then
      echo "already installed: $dst"
      return 0
    fi
    if [ "$FORCE" = 1 ] || [ "$(readlink "$dst")" = "$src" ]; then
      rm "$dst"
    else
      echo "skipped: $dst is a symlink to somewhere else (use --force)" >&2
      status=1
      return 0
    fi
  elif [ -e "$dst" ]; then
    if [ -f "$dst/$MARKER" ] || [ "$FORCE" = 1 ]; then
      rm -rf "$dst"
    else
      echo "skipped: $dst already exists and was not installed by this script (use --force)" >&2
      status=1
      return 0
    fi
  fi
  if [ "$MODE" = link ]; then
    ln -s "$src" "$dst"
  else
    cp -R "$src" "$dst"
    printf '%s\n' "$REPO_DIR" >"$dst/$MARKER"
  fi
  echo "installed: $skill -> $dst ($MODE)"
}

uninstall_one() {
  local dest="$1" skill="$2"
  local dst="$dest/$skill"
  if [ -L "$dst" ]; then
    case "$(readlink "$dst")" in
      "$REPO_DIR"/skills/*)
        rm "$dst"
        echo "removed: $dst"
        ;;
      *) echo "kept: $dst points elsewhere" ;;
    esac
  elif [ -f "$dst/$MARKER" ]; then
    rm -rf "$dst"
    echo "removed: $dst"
  fi
}

for dest in "${DESTS[@]}"; do
  for s in "${SKILLS[@]}"; do
    if [ "$ACTION" = install ]; then install_one "$dest" "$s"; else uninstall_one "$dest" "$s"; fi
  done
done
exit "$status"
