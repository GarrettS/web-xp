#!/usr/bin/env bats
#
# pre-commit-check runs on the staged drafts before Codex in each round of
# code-loop.sh --drafts.

load 'drafts_helper'

@test "each round runs pre-commit-check before Codex, and Codex does not run while it reports a problem" {
  # A draft with a problem pre-commit-check finds. The file on disk has none.
  stage Write "{file_path: \"$P/js/a.js\", content: \"const a = 1;\\ndebugger;\\n\"}"
  review
  [ "$status" -eq 0 ]
  assert_output_matches "pre-commit-check reported problems"
  assert_output_matches "Codex did not run"
  assert_output_matches "debugger"
  [ "$(codex_calls)" -eq 0 ]
  [ ! -f "$(state_file drafts-reviewed)" ]
  # The check is not a review round: no round is numbered or counted.
  [ ! -f "$(state_file drafts-runs)" ]
  [ ! -f "$(state_file drafts-rounds)" ]
  grep -q 'debugger' "$P"/.web-xp-drafts/reviews/*-pre-commit-check.txt

  # Claude fixes the draft. pre-commit-check passes, and Codex runs.
  stage Write "{file_path: \"$P/js/a.js\", content: \"const a = 2;\\n\"}"
  review
  [ "$status" -eq 0 ]
  [ "$(codex_calls)" -gt 0 ]
  assert_output_matches "Codex agrees"
}

@test "pre-commit-check checks the drafts, not only the files on disk" {
  # The file on disk has the problem; the draft removes it.
  printf 'const a = 1;\ndebugger;\n' > "$P/js/a.js"
  stage Write "{file_path: \"$P/js/a.js\", content: \"const a = 2;\\n\"}"
  review
  [ "$(codex_calls)" -gt 0 ]
}

@test "a problem in a file the change does not touch does not stop the round" {
  printf 'const b = 1;\ndebugger;\n' > "$P/js/b.js"
  git_t -C "$P" add js/b.js
  git_t -C "$P" commit -qm "old problem"
  stage_edit css/a.css red blue
  review
  [ "$(codex_calls)" -gt 0 ]
}
