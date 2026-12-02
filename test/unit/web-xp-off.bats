#!/usr/bin/env bats

load 'test_helper'

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  OFF="$REPO_ROOT/bin/web-xp-off"
  ON="$REPO_ROOT/bin/web-xp-on"
  TMP_WORK="$(mktemp -d)"
  cd "$TMP_WORK"
}

teardown() {
  cd /
  rm -rf "$TMP_WORK"
}

@test "web-xp-off removes the managed block from CLAUDE.md" {
  bash "$ON" claude
  run bash "$OFF" claude
  [ "$status" -eq 0 ]
  if [ -f CLAUDE.md ]; then
    ! grep -Fq 'BEGIN WEB-XP' CLAUDE.md
  fi
}

@test "web-xp-off pauses the review loop, creating prd/project.md" {
  run bash "$OFF" claude
  [ "$status" -eq 0 ]
  assert_file_exists prd/project.md
  grep -iqE 'review-loop:[[:space:]]*off' prd/project.md
}

@test "web-xp-off flips an existing review-loop flag to off" {
  mkdir -p prd
  printf 'review-loop: auto\n' > prd/project.md
  run bash "$OFF" claude
  [ "$status" -eq 0 ]
  grep -iqE 'review-loop:[[:space:]]*off' prd/project.md
  run cat prd/project.md
  assert_output_not_matches 'review-loop:[[:space:]]*auto'
}

@test "web-xp-on resumes a review loop paused by web-xp-off" {
  mkdir -p prd
  printf 'review-loop: off\n' > prd/project.md
  run bash "$ON" claude
  [ "$status" -eq 0 ]
  grep -iqE 'review-loop:[[:space:]]*auto' prd/project.md
  run cat prd/project.md
  assert_output_not_matches 'review-loop:[[:space:]]*off'
}
