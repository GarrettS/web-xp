# review-findings.sh — the rules for which findings reach the user, and the
# round limit.
#
# Sourced by code-loop.sh (the staged-drafts loop), review-stop-hook.sh, and
# review-draft-hook.sh, so all three apply the same rules.
#
# Each finding is a JSON object with: file, line, rule, problem, fix (the fix
# Codex proposes), trigger, dispute, and cost. A finding reaches the user only
# as one of four kinds:
#   - user decision: Codex filled "trigger", which it does only when whether
#     the finding is a problem depends on the use-case or product intent.
#   - dispute Codex could not refute: "dispute" is "unrefuted". Codex sets it
#     when Claude gave a concrete reason against the finding (a quote from the
#     standard or a concrete case), Codex checked it, and could not show it
#     wrong.
#   - trade-off: "dispute" is "trade-off" and "cost" holds the cost facts.
#     Codex sets it when Claude objected to the proposed fix's cost with facts
#     Codex can check (added files, network requests, bytes, other code the fix
#     changes), Codex confirmed the facts, no cheaper fix meets the rule, and
#     Codex still keeps the finding. Without cost facts it is not a trade-off.
#   - not fixed by Claude: any other finding still open at the round limit.
# Any finding of the last kind is Claude's to fix, and keeps the loop going.
#
# Round limit: a round counts only when a finding from the previous round comes
# back. Two findings are the same finding when they have the same file and the
# same rule. A round in which every finding is new does not count.

findings_round_limit=3

# jq definition of a finding's kind, used by the functions below.
findings_kind_jq='def kind: if (.trigger // "") != "" then "user decision"
  elif (.dispute // "") == "unrefuted" then "dispute Codex could not refute"
  elif (.dispute // "") == "trade-off" and (.cost // "") != "" then "trade-off"
  else "not fixed by Claude" end;'

# Print how many findings in the current round came back from the previous
# round (same file and same rule).
#   $1 previous round's findings file, $2 current round's findings file
findings_returning() {
  jq -n --slurpfile prev "$1" --slurpfile cur "$2" '
    ($prev[0] | map([.file, .rule])) as $old
    | [$cur[0][] | select([.file, .rule] as $k | $old | index([$k]))] | length' 2>/dev/null \
    || echo 0
}

# Succeeds when the ask-user marker may end the loop: at least one open finding
# is a user decision, and no open finding is one Claude can fix.
#   $1 findings file
findings_ready_for_user() {
  jq -e "${findings_kind_jq}
    (map(select(kind == \"user decision\")) | length) > 0
    and all(.[]; kind != \"not fixed by Claude\")" "$1" >/dev/null 2>&1
}

# Print the findings for Claude: each one with Codex's proposed fix, and its
# kind when it is not Claude's to fix.
#   $1 findings file
findings_for_claude() {
  jq -r "${findings_kind_jq}"'
    .[] | "  - \(.file):\(.line) [\(.rule)] \(.problem)"
    + (if (.fix // "") != "" then "\n      fix: " + .fix else "" end)
    + (if kind != "not fixed by Claude" then "\n      kind: " + kind else "" end)
    + (if (.trigger // "") != "" then "\n      how it happens: " + .trigger else "" end)
    + (if kind == "trade-off" then "\n      cost: " + .cost else "" end)' "$1" 2>/dev/null
}

# Print the open findings for the user, in Codex's words, each labeled with its
# kind: user decision, dispute Codex could not refute, trade-off, or not fixed
# by Claude.
#   $1 findings file
findings_for_user() {
  jq -r "${findings_kind_jq}"'
    .[] | "  - [\(kind)] \(.file):\(.line) [\(.rule)] \(.problem)"
    + (if (.fix // "") != "" then "\n      proposed fix: " + .fix else "" end)
    + (if (.trigger // "") != "" then "\n      how it happens: " + .trigger else "" end)
    + (if kind == "trade-off" then "\n      cost: " + .cost else "" end)' "$1" 2>/dev/null
}
