#!/usr/bin/env bats
#
# The staged-drafts review (code-loop.sh --drafts), and applying the drafts
# through the staging hook when the loop ends.

load 'drafts_helper'

@test "a CSS and a JS draft are reviewed in one Codex run, with target paths in the diff" {
  stage_edit css/a.css red blue
  stage_edit js/a.js 1 2
  review
  [ "$status" -eq 0 ]
  [ "$(grep -c 'The change under review' "$TMP/prompts")" -eq 1 ]
  diff_file="$(ls "$P"/.web-xp-drafts/reviews/*/change.diff)"
  grep -qx '+++ b/css/a.css' "$diff_file"
  grep -qx -- '--- a/js/a.js' "$diff_file"
  run cat "$TMP/prompts"
  assert_output_matches "css/a.css  $P/.web-xp-drafts/staged/css/a.css"
  assert_output_matches "Resolve relative references"
}

@test "a staged draft outside scope is left out of the review" {
  mkdir -p "$P/.web-xp-drafts/staged/test"
  printf 'x\n' > "$P/.web-xp-drafts/staged/test/a.js"
  printf 'x\n' > "$P/.web-xp-drafts/staged/notes.md"
  stage_edit css/a.css red blue
  review
  [ "$status" -eq 0 ]
  run cat "$(ls "$P"/.web-xp-drafts/reviews/*/change.diff)"
  assert_output_not_matches "test/a.js"
  assert_output_not_matches "notes.md"
}

@test "a clean review records the drafts, and the call that applies one reaches the prompt" {
  stage_edit css/a.css red blue
  review
  [ "$status" -eq 0 ]
  assert_output_matches "Codex agrees"
  grep -q '^clean [0-9a-f]* css/a.css$' "$(state_file drafts-reviewed)"
  stage_edit css/a.css red blue
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "a Write or Edit whose result differs from the reviewed draft is blocked" {
  stage_edit css/a.css red blue
  review
  stage_edit css/a.css red green
  [ "$status" -eq 2 ]
  stage Write "{file_path: \"$P/css/a.css\", content: \"different\"}"
  [ "$status" -eq 2 ]
  assert_output_matches "STAGED"
  [ ! -f "$(state_file drafts-reviewed)" ]
}

@test "findings keep the loop open, and the apply call stays blocked" {
  stage_edit css/a.css red blue
  review FINDINGS="$FINDING"
  [ "$status" -eq 0 ]
  assert_output_matches "1 finding"
  assert_output_matches "blue is hardcoded"
  [ ! -f "$(state_file drafts-reviewed)" ]
  stage_edit css/a.css red blue
  [ "$status" -eq 2 ]
}

@test "each finding states a proposed fix, and Codex is asked for one" {
  stage_edit css/a.css red blue
  review FINDINGS="$FINDING"
  assert_output_matches "fix: use a token"
  grep -q 'state the fix you propose' "$TMP/prompts"
  grep -q 'unrefuted' "$TMP/prompts"
}

@test "a round in which Codex reports only new findings does not count" {
  stage_edit css/a.css red blue
  review FINDINGS="$FINDING"
  [ ! -f "$(state_file drafts-rounds)" ]
  review FINDINGS="$OTHER_FINDING"
  [ ! -f "$(state_file drafts-rounds)" ]
  review FINDINGS="$OTHER_FINDING"
  [ "$(cat "$(state_file drafts-rounds)")" = "1" ]
}

@test "a finding Claude could fix does not reach the user before the round limit" {
  stage_edit css/a.css red blue
  # The first run's findings are new; the next three runs each count.
  review FINDINGS="$FINDING"
  review FINDINGS="$FINDING"
  review FINDINGS="$FINDING"
  [ "$(cat "$(state_file drafts-rounds)")" = "2" ]
  [ ! -f "$(state_file drafts-reviewed)" ]
  assert_output_not_matches "Review loop ended"
  review FINDINGS="$FINDING"
  assert_output_matches "Review loop ended: the round limit \(3 counted rounds\)"
  assert_output_matches "\[not fixed by Claude\] css/a.css:2 \[Colors\] blue is hardcoded"
  assert_output_not_matches "with the user"
  grep -q '^open ' "$(state_file drafts-reviewed)"
}

@test "at the end the user sees each open finding labeled with its kind" {
  stage_edit css/a.css red blue
  review FINDINGS="$MIXED_FINDINGS"
  : > "$P/.git/.web-xp-review-ask-user"
  review FINDINGS="$MIXED_FINDINGS"
  stage_edit css/a.css red blue
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.systemMessage
    | test("NOT reviewed clean")
    and test("\\[user decision\\] js/a.js:1 \\[Intent\\] two carts")
    and test("\\[dispute Codex could not refute\\] css/a.css:2 \\[Colors\\] blue is hardcoded")' >/dev/null
}

@test "findings shown to the user come from a review of the drafts as they are at handoff" {
  stage_edit css/a.css red blue
  # Reach the round limit with the same finding.
  review FINDINGS="$FINDING"
  review FINDINGS="$FINDING"
  review FINDINGS="$FINDING"
  review FINDINGS="$FINDING"
  assert_output_matches "Review loop ended: the round limit"
  # Claude fixes that finding in a new version of the draft. Codex reviews the
  # new version and reports only a different finding.
  stage_edit css/a.css blue navy
  before="$(codex_calls)"
  review FINDINGS="$OTHER_FINDING"
  [ "$(codex_calls)" -gt "$before" ]
  assert_output_matches "Review loop ended: the round limit"
  assert_output_matches "price is vague"
  assert_output_not_matches "blue is hardcoded"
  stage_edit css/a.css red navy
  echo "$output" | jq -e '.systemMessage | test("price is vague") and (test("blue is hardcoded") | not)' >/dev/null
}

@test "the ask-user marker ends the loop with the findings of a review of the current drafts" {
  stage_edit css/a.css red blue
  review FINDINGS="$MIXED_FINDINGS"
  before="$(codex_calls)"
  : > "$P/.git/.web-xp-review-ask-user"
  # Claude fixed the finding it could fix; the user decision is left.
  decision_only="$(jq -c '[.[] | select(.trigger != "")]' <<< "$MIXED_FINDINGS")"
  review FINDINGS="$decision_only"
  [ "$status" -eq 0 ]
  assert_output_matches "Review loop ended: a question for the user"
  [ "$(codex_calls)" -gt "$before" ]
  assert_output_not_matches "blue is hardcoded"
  [ ! -f "$P/.git/.web-xp-review-ask-user" ]
  grep -q '^open ' "$(state_file drafts-reviewed)"
}

@test "the ask-user marker does not end the loop when no open finding is a user decision" {
  stage_edit css/a.css red blue
  review FINDINGS="$FINDING"
  before="$(codex_calls)"
  : > "$P/.git/.web-xp-review-ask-user"
  review FINDINGS="$FINDING"
  assert_output_matches "did not end the loop"
  assert_output_not_matches "Review loop ended"
  [ "$(codex_calls)" -gt "$before" ]
  [ ! -f "$P/.git/.web-xp-review-ask-user" ]
}

@test "the ask-user marker does not end the loop while a finding Claude can fix is open" {
  both="$(jq -c '. + [{"file":"js/a.js","line":1,"rule":"Intent","problem":"two carts","fix":"ask","trigger":"a buyer opens two carts"}]' <<< "$FINDING")"
  stage_edit css/a.css red blue
  review FINDINGS="$both"
  : > "$P/.git/.web-xp-review-ask-user"
  review FINDINGS="$both"
  assert_output_matches "did not end the loop"
  assert_output_not_matches "Review loop ended"
}

@test "a user message does not reset the round count; only a new change does" {
  stage_edit css/a.css red blue
  review FINDINGS="$FINDING"
  review FINDINGS="$FINDING"
  review FINDINGS="$FINDING"
  [ "$(cat "$(state_file drafts-rounds)")" = "2" ]
  # The install registers no UserPromptSubmit hook, so nothing runs on a user
  # message that could clear the count.
  run grep -c UserPromptSubmit "$REPO_ROOT/bin/install.sh"
  [ "$output" = "0" ]
  # Apply the draft (the file on disk equals it), then stage a new change.
  cp "$P/.web-xp-drafts/staged/css/a.css" "$P/css/a.css"
  stage_edit js/a.js 1 2
  [ ! -f "$(state_file drafts-rounds)" ]
}

@test "a draft Codex changes fails the review" {
  stage_edit css/a.css red blue
  review MUTATE="$P/.web-xp-drafts/staged/css/a.css"
  [ "$status" -eq 3 ]
  assert_output_matches "changed while Codex reviewed it"
  grep -q 'decision: failed' "$P"/.web-xp-drafts/reviews/*/record.txt
  [ ! -f "$(state_file drafts-reviewed)" ]
}

@test "a failed review records nothing, so the apply call stays blocked" {
  stage_edit css/a.css red blue
  review CODEX_FAIL=1
  [ "$status" -eq 3 ]
  grep -q 'decision: did not complete' "$P"/.web-xp-drafts/reviews/*/record.txt
  stage_edit css/a.css red blue
  [ "$status" -eq 2 ]
}

@test "each round keeps the drafts, the diff, the findings, and a record" {
  stage_edit css/a.css red blue
  review FINDINGS="$FINDING"
  dir="$(ls -d "$P"/.web-xp-drafts/reviews/*-round-1)"
  assert_file_exists "$dir/drafts/css/a.css"
  assert_file_exists "$dir/change.diff"
  jq -e '.[0].problem == "blue is hardcoded"' "$dir/findings.json"
  grep -q '^round: 1$' "$dir/record.txt"
  grep -q '^decision: findings (1)$' "$dir/record.txt"
  grep -q '^time: ' "$dir/record.txt"
  grep -q '^  css/a.css [0-9a-f]*$' "$dir/record.txt"
}

@test "Codex gets Claude's responses from the worktree root" {
  stage_edit css/a.css red blue
  printf 'Response text.\n' > "$P/.web-xp-review-responses.md"
  review
  grep -q 'Response text.' "$TMP/prompts"
}
