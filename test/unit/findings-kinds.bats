#!/usr/bin/env bats
#
# The rules for which findings reach the user (review-findings.sh): the four
# kinds, the trade-off rule, and when the ask-user marker may end the loop.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  # shellcheck source=../../tools/review-findings.sh
  . "$REPO_ROOT/tools/review-findings.sh"
  TMP="$(mktemp -d)"
}

teardown() { rm -rf "$TMP"; }

# Write a findings file with one finding.
#   $1 file name, $2 trigger, $3 dispute, $4 cost
one_finding() {
  jq -n --arg t "$2" --arg d "$3" --arg c "$4" \
    '[{file: "css/a.css", line: 2, rule: "Colors", problem: "blue is hardcoded", fix: "use a token", trigger: $t, dispute: $d, cost: $c}]' \
    > "$TMP/$1"
}

@test "the user sees four kinds of finding, each labeled" {
  jq -n '[
    {file: "a", line: 1, rule: "R1", problem: "p1", fix: "f1", trigger: "a buyer opens two carts"},
    {file: "b", line: 1, rule: "R2", problem: "p2", fix: "f2", trigger: "", dispute: "unrefuted"},
    {file: "c", line: 1, rule: "R3", problem: "p3", fix: "f3", trigger: "", dispute: "trade-off", cost: "adds 2 files and 1 network request"},
    {file: "d", line: 1, rule: "R4", problem: "p4", fix: "f4", trigger: ""}
  ]' > "$TMP/f.json"
  run findings_for_user "$TMP/f.json"
  [[ "$output" == *"[user decision] a:1 [R1] p1"* ]]
  [[ "$output" == *"[dispute Codex could not refute] b:1 [R2] p2"* ]]
  [[ "$output" == *"[trade-off] c:1 [R3] p3"* ]]
  [[ "$output" == *"cost: adds 2 files and 1 network request"* ]]
  [[ "$output" == *"[not fixed by Claude] d:1 [R4] p4"* ]]
  [[ "$output" == *"proposed fix: f1"* ]]
}

@test "a cost reason counts only when Codex confirmed its facts and no cheaper fix meets the rule" {
  # Codex marks a trade-off, with the facts it confirmed, only when no cheaper
  # fix meets the rule. A trade-off mark without cost facts is not a trade-off:
  # the finding stays Claude's to fix.
  one_finding nofacts.json "" "trade-off" ""
  run findings_for_user "$TMP/nofacts.json"
  [[ "$output" == *"[not fixed by Claude]"* ]]
  one_finding facts.json "" "trade-off" "adds 2 files"
  run findings_for_user "$TMP/facts.json"
  [[ "$output" == *"[trade-off]"* ]]
  # Codex is told the conditions for a trade-off.
  run grep -c 'only when you confirmed the facts, no cheaper fix meets the rule, and you keep the finding' "$REPO_ROOT/tools/code-loop.sh"
  [ "$output" = "1" ]
  run grep -c 'propose a cheaper fix that meets the rule' "$REPO_ROOT/tools/code-loop.sh"
  [ "$output" = "1" ]
}

@test "a reason that is not a rule quote, a concrete case, or a checkable cost does not count" {
  one_finding plain.json "" "" ""
  run findings_for_user "$TMP/plain.json"
  [[ "$output" == *"[not fixed by Claude]"* ]]
  run grep -c 'does not count: raise the finding again with' "$REPO_ROOT/tools/code-loop.sh"
  [ "$output" = "1" ]
}

@test "the marker may end the loop when every open finding is a user decision, an unrefuted dispute, or a trade-off" {
  jq -n '[
    {file: "a", line: 1, rule: "R1", problem: "p1", fix: "f1", trigger: "two carts"},
    {file: "b", line: 1, rule: "R2", problem: "p2", fix: "f2", trigger: "", dispute: "unrefuted"},
    {file: "c", line: 1, rule: "R3", problem: "p3", fix: "f3", trigger: "", dispute: "trade-off", cost: "adds 2 files"}
  ]' > "$TMP/ready.json"
  findings_ready_for_user "$TMP/ready.json"
}

@test "the marker may not end the loop without a user decision, or with a finding Claude can fix" {
  one_finding trade.json "" "trade-off" "adds 2 files"
  ! findings_ready_for_user "$TMP/trade.json"
  jq -n '[
    {file: "a", line: 1, rule: "R1", problem: "p1", fix: "f1", trigger: "two carts"},
    {file: "c", line: 1, rule: "R3", problem: "p3", fix: "f3", trigger: "", dispute: "trade-off", cost: ""}
  ]' > "$TMP/mixed.json"
  ! findings_ready_for_user "$TMP/mixed.json"
}

@test "a round counts only when a finding with the same file and rule comes back" {
  one_finding prev.json "" "" ""
  jq -n '[{file: "css/a.css", line: 9, rule: "Colors", problem: "other words", fix: "x", trigger: ""}]' > "$TMP/same.json"
  jq -n '[{file: "css/a.css", line: 2, rule: "Naming", problem: "p", fix: "x", trigger: ""}]' > "$TMP/new.json"
  [ "$(findings_returning "$TMP/prev.json" "$TMP/same.json")" = "1" ]
  [ "$(findings_returning "$TMP/prev.json" "$TMP/new.json")" = "0" ]
}
