#!/usr/bin/env bats

load 'test_helper'

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  BUILD_SCRIPT="$REPO_ROOT/tools/build-adapter-skills.sh"
  CASE_DIR="$(mktemp -d)"
  git -C "$CASE_DIR" init -q
  mkdir -p "$CASE_DIR/tools"
  cp "$BUILD_SCRIPT" "$CASE_DIR/tools/build-adapter-skills.sh"

  for skill_name in web-xp web-xp-check web-xp-review web-xp-on web-xp-off; do
    write_file "adapters/shared-base/skills/${skill_name}.md" "# ${skill_name}

## Activation

Activate when explicitly invoked by name.

## Purpose

Body for ${skill_name}"
  done

  run bash -lc "cd \"$CASE_DIR\" && bash tools/build-adapter-skills.sh >/dev/null"
  [ "$status" -eq 0 ]
  TARGET="$CASE_DIR/adapters/claude/web-xp/SKILL.md"
}

teardown() {
  rm -rf "$CASE_DIR"
}

write_file() {
  local relpath="$1"
  local content="$2"
  mkdir -p "$(dirname "$CASE_DIR/$relpath")"
  printf '%s\n' "$content" > "$CASE_DIR/$relpath"
}

@test "generated Claude skill keeps YAML frontmatter first" {
  first_line="$(head -1 "$TARGET")"
  [ "$first_line" = "---" ]
}

@test "generated Claude skill has DO NOT EDIT header after frontmatter" {
  run awk 'BEGIN{delim=0; header=0} {if ($0 == "---") delim++; if (index($0, "DO NOT EDIT") > 0 && delim == 2) header=1} END{exit header ? 0 : 1}' "$TARGET"
  [ "$status" -eq 0 ]
}

@test "generated Claude skill has no DO NOT EDIT header before frontmatter" {
  run awk 'BEGIN{delim=0; bad=0} {if (index($0, "DO NOT EDIT") > 0 && delim < 2) bad=1; if ($0 == "---") delim++} END{exit bad ? 0 : 1}' "$TARGET"
  [ "$status" -eq 1 ]
}

@test "check-web-xp-sync rebuilds the contract templates from AGENT.md" {
  cp "$REPO_ROOT/tools/check-web-xp-sync.sh" "$CASE_DIR/tools/check-web-xp-sync.sh"
  cp "$REPO_ROOT/tools/build-contracts.sh" "$CASE_DIR/tools/build-contracts.sh"
  write_file "adapters/shared-base/AGENT.md" "# Contract

## Review Workflow Loop"
  write_file "adapters/claude/overlay.md" "## Claude Code"
  write_file "adapters/codex/overlay.md" "## Codex"

  run bash -lc "cd \"$CASE_DIR\" && bash tools/check-web-xp-sync.sh"
  [ "$status" -eq 0 ]
  grep -q '^## Review Workflow Loop$' "$CASE_DIR/adapters/claude/CLAUDE.example.md"
  grep -q '^## Review Workflow Loop$' "$CASE_DIR/adapters/codex/CODEX.example.md"
}

@test "committed contract templates match the build from AGENT.md" {
  mkdir -p "$CASE_DIR/adapters/shared-base" "$CASE_DIR/adapters/claude" "$CASE_DIR/adapters/codex"
  cp "$REPO_ROOT/tools/build-contracts.sh" "$CASE_DIR/tools/build-contracts.sh"
  cp "$REPO_ROOT/adapters/shared-base/AGENT.md" "$CASE_DIR/adapters/shared-base/AGENT.md"
  cp "$REPO_ROOT/adapters/claude/overlay.md" "$CASE_DIR/adapters/claude/overlay.md"
  cp "$REPO_ROOT/adapters/codex/overlay.md" "$CASE_DIR/adapters/codex/overlay.md"

  run bash -lc "cd \"$CASE_DIR\" && bash tools/build-contracts.sh"
  [ "$status" -eq 0 ]
  cmp "$CASE_DIR/adapters/claude/CLAUDE.example.md" "$REPO_ROOT/adapters/claude/CLAUDE.example.md"
  cmp "$CASE_DIR/adapters/codex/CODEX.example.md" "$REPO_ROOT/adapters/codex/CODEX.example.md"
}
