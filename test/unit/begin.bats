#!/usr/bin/env bats
#
# The begin command: start a task in a fresh worktree, refusing a duplicate.

load 'test_helper'

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  BEGIN="$REPO_ROOT/tools/begin.sh"
  TMP="$(cd "$(mktemp -d)" && pwd -P)"
  mkdir -p "$TMP/repo"
  git -C "$TMP/repo" init -q
  git -C "$TMP/repo" symbolic-ref HEAD refs/heads/main
  printf 'a\n' > "$TMP/repo/a.txt"
  git -C "$TMP/repo" -c user.email=t@t -c user.name=t add -A
  git -C "$TMP/repo" -c user.email=t@t -c user.name=t commit -qm base
}

teardown() { rm -rf "$TMP"; }

@test "begin creates a worktree for a fresh issue" {
  ( cd "$TMP/repo" && bash "$BEGIN" GAR-42 fix/GAR-42-cal )
  [ -d "$TMP/repo-GAR-42-cal" ]
  git -C "$TMP/repo" show-ref --verify --quiet refs/heads/fix/GAR-42-cal
}

@test "begin refuses when a branch for the issue already exists" {
  ( cd "$TMP/repo" && bash "$BEGIN" GAR-42 fix/GAR-42-cal )
  run bash -c "cd '$TMP/repo' && bash '$BEGIN' GAR-42 feat/GAR-42-other"
  [ "$status" -eq 1 ]
  echo "$output" | grep -qi "already begun"
  [ ! -d "$TMP/repo-GAR-42-other" ]
}

@test "begin --new creates despite a match" {
  ( cd "$TMP/repo" && bash "$BEGIN" GAR-42 fix/GAR-42-cal )
  run bash -c "cd '$TMP/repo' && bash '$BEGIN' GAR-42 feat/GAR-42-other --new"
  [ "$status" -eq 0 ]
  [ -d "$TMP/repo-GAR-42-other" ]
}

@test "begin refuses outside a git repository" {
  run bash -c "cd '$TMP' && bash '$BEGIN' GAR-42 fix/GAR-42-cal"
  [ "$status" -eq 2 ]
}

@test "begin requires an issue id and a branch" {
  run bash -c "cd '$TMP/repo' && bash '$BEGIN' GAR-42"
  [ "$status" -eq 2 ]
}
