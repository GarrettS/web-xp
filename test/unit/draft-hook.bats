#!/usr/bin/env bats
#
# The staging hook (review-draft-hook.sh): it saves a Write or Edit to app code
# as a draft and blocks the call before the permission prompt.

load 'drafts_helper'

@test "a call to an out-of-scope file passes with no decision" {
  stage Write "{file_path: \"$P/notes.md\", content: \"x\"}"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ ! -d "$P/.web-xp-drafts" ]
}

@test "a project without a Web XP contract is left alone" {
  rm "$P/CLAUDE.md"
  stage Write "{file_path: \"$P/css/a.css\", content: \"x\"}"
  [ "$status" -eq 0 ]
  [ ! -d "$P/.web-xp-drafts" ]
}

@test "an in-scope Write is staged and blocked, so no prompt shows the unreviewed code" {
  stage Write "{file_path: \"$P/css/a.css\", content: \".price {\\n  color: blue;\\n}\\n\"}"
  [ "$status" -eq 2 ]
  assert_output_matches "STAGED, NOT REJECTED"
  assert_output_matches "code-loop.sh --drafts"
  grep -q 'color: blue' "$P/.web-xp-drafts/staged/css/a.css"
  grep -q 'color: red' "$P/css/a.css"
}

@test "a Write to a new folder is staged" {
  stage Write "{file_path: \"$P/css/new/b.css\", content: \"b\"}"
  [ "$status" -eq 2 ]
  assert_file_exists "$P/.web-xp-drafts/staged/css/new/b.css"
}

@test "an Edit applies to the file on disk when no draft is staged" {
  stage_edit css/a.css red blue
  [ "$status" -eq 2 ]
  grep -q 'color: blue' "$P/.web-xp-drafts/staged/css/a.css"
}

@test "an Edit applies to the staged draft when there is one" {
  stage_edit css/a.css red blue
  stage_edit css/a.css blue green
  [ "$status" -eq 2 ]
  grep -q 'color: green' "$P/.web-xp-drafts/staged/css/a.css"
}

@test "an Edit whose old_string is not found is not staged" {
  stage_edit css/a.css purple blue
  [ "$status" -eq 2 ]
  assert_output_matches "not staged: old_string was not found"
  [ ! -f "$P/.web-xp-drafts/staged/css/a.css" ]
}

@test "an Edit whose old_string occurs twice needs replace_all" {
  printf 'a a\n' > "$P/js/a.js"
  stage_edit js/a.js a b
  [ "$status" -eq 2 ]
  assert_output_matches "found 2 times"
  stage Edit "{file_path: \"$P/js/a.js\", old_string: \"a\", new_string: \"b\", replace_all: true}"
  [ "$status" -eq 2 ]
  [ "$(cat "$P/.web-xp-drafts/staged/js/a.js")" = "b b" ]
}

@test "a Write that gives a staged file its content on disk removes the draft" {
  stage_edit css/a.css red blue
  assert_file_exists "$P/.web-xp-drafts/staged/css/a.css"
  stage Write "{file_path: \"$P/css/a.css\", content: \".price {\\n  color: red;\\n}\\n\"}"
  [ "$status" -eq 2 ]
  assert_output_matches "staged draft of css/a.css is removed"
  [ ! -f "$P/.web-xp-drafts/staged/css/a.css" ]
  grep -q 'color: red' "$P/css/a.css"
}

@test "a write into .web-xp-drafts is refused" {
  stage Write "{file_path: \"$P/.web-xp-drafts/staged/css/a.css\", content: \"x\"}"
  [ "$status" -eq 2 ]
  assert_output_matches "do not write into .web-xp-drafts"
}

@test "an in-scope MultiEdit, or a call the hook cannot read, is blocked" {
  stage MultiEdit "{file_path: \"$P/css/a.css\", edits: []}"
  [ "$status" -eq 2 ]
  assert_output_matches "Send a Write call"
  stage Edit "{file_path: \"$P/css/a.css\", old_string: 5}"
  [ "$status" -eq 2 ]
  assert_output_matches "Send a Write call"
}

@test "a draft staged when none is staged starts a new change at round zero" {
  mkdir -p "$WEB_XP_STATE_DIR"
  echo 2 > "$(state_file drafts-rounds)"
  stage_edit css/a.css red blue
  [ ! -f "$(state_file drafts-rounds)" ]
}

@test "a draft added to a staged change keeps the round count" {
  stage_edit css/a.css red blue
  mkdir -p "$WEB_XP_STATE_DIR"
  echo 2 > "$(state_file drafts-rounds)"
  stage_edit js/a.js 1 2
  [ "$(cat "$(state_file drafts-rounds)")" = "2" ]
}

@test "git worktree remove deletes the drafts folder with the worktree" {
  git -C "$P" worktree add -q -b task "$TMP/wt"
  P="$TMP/wt"
  stage_edit css/a.css red blue
  assert_dir_exists "$TMP/wt/.web-xp-drafts"
  git -C "$TMP/p" worktree remove "$TMP/wt"
  [ ! -e "$TMP/wt" ]
}
