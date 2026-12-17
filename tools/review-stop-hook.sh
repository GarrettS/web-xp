#!/usr/bin/env bash
#
# review-stop-hook.sh — Claude Code Stop hook for the Web XP code review.
#
# When Claude tries to finish a turn in which it wrote app code, this hook RUNS
# the review itself and judges
# the fresh result. It does not ask Claude to run the review, and it does not read
# review state in the worktree or its git dir to decide — the agent can write
# those files, so trusting them lets the agent skip or fake the review. It reads
# only the staged-drafts review record, which is in the state dir outside the
# worktree.
#
# What it does, in the worktree this session is editing:
#   1. If the worktree has no uncommitted in-scope code change, allow the stop.
#      If this turn wrote no app code (review-turn.sh), allow the stop: an
#      answer to a question is never reviewed, even when code from an earlier
#      turn is still uncommitted.
#   2. If this task is marked exempt (a per-task off-switch the maintainer sets,
#      kept outside the worktree so the agent cannot set it), allow the stop.
#   3. Otherwise run code-loop.sh (Codex) on the worktree, now, and wait:
#        - completed with zero findings  -> allow the stop.
#        - findings, or the review failed -> block, with the findings and
#          Codex's proposed fixes in the message, so Claude fixes them and tries
#          again.
#      The ask-user marker lets one stop through only when the findings are
#      ready for the user: at least one is a user decision, and none is a
#      finding Claude can fix (review-findings.sh has the rules).
#   4. The round limit allows the stop after three counted rounds on one
#      change. A round counts only when a finding from the previous round comes
#      back; a review that did not complete also counts, so a broken reviewer
#      never traps the turn. The count is kept until the change comes back
#      clean or is committed or discarded; a new turn or a user message does
#      not reset it. At the limit the user sees each open finding in Codex's
#      words, labeled with its kind.
#   Every handoff to the user comes after a Codex run on the code as it is
#   now, so the user never sees findings from an earlier version.
#
# Changes the staged-drafts loop already reviewed (code-loop.sh --drafts) are not
# reviewed again: when every in-scope uncommitted file has the content of a
# draft in the loop's review record, the stop is allowed.
#
# Which worktree: the one this session last edited, recorded per session id by the
# PostToolUse hook (review-touch-hook.sh). A session launched on main that works in
# a feature worktree is reviewed on the feature worktree.
#
# Fail-safe: on any missing field, missing record, or setup error it stays silent
# and ALLOWS the stop. It only ever blocks on a review it ran itself.
#
# Codex runs for a couple of minutes, so the Stop hook needs a raised timeout in
# settings.json (around 600s). install.sh sets it.
#
set -uo pipefail

# Sibling scripts, located by this script's own directory (pure bash, no external
# `dirname`): the scope filter, the review runner, the staged-drafts paths, and
# the rules for which findings reach the user. code-loop.sh uses the same scope
# filter and rules, so the hook and the run agree.
script_dir="$(cd "${0%/*}" 2>/dev/null && pwd)"
scope_filter="${script_dir}/review-scope.sh"
loop="${script_dir}/code-loop.sh"
drafts_lib="${script_dir}/review-drafts.sh"
findings_lib="${script_dir}/review-findings.sh"
turn_lib="${script_dir}/review-turn.sh"

# Input arrives as JSON on stdin. The session id names whose worktree record to
# read.
input="$(cat 2>/dev/null || true)"
command -v jq >/dev/null 2>&1 || exit 0
session="$(printf '%s' "$input" | jq -r '.session_id // empty' 2>/dev/null || true)"
[ -n "$session" ] || exit 0

# The worktree this session is editing, recorded by the PostToolUse hook. No
# record means this session has edited nothing through Edit/Write, so there is
# nothing to gate.
state_dir="${WEB_XP_STATE_DIR:-$HOME/.web-xp/state}"
wt="$(cat "${state_dir}/${session}.wt" 2>/dev/null || true)"
[ -n "$wt" ] || exit 0

# Enter that worktree and run every check there. A stale record (worktree removed)
# fails this and allows the stop.
git -C "$wt" rev-parse --is-inside-work-tree >/dev/null 2>&1 || exit 0
cd "$wt" 2>/dev/null || exit 0

# --- gates: stay silent (allow the stop) unless everything lines up ---
[ -f AGENTS.md ] || [ -f CLAUDE.md ] || [ -f CODEX.md ] || exit 0
command -v codex >/dev/null 2>&1 || exit 0
[ -f "$HOME/.web-xp/code-guidelines.md" ] || exit 0
[ -f "$scope_filter" ] || exit 0
[ -f "$loop" ] || exit 0
[ -f "$findings_lib" ] || exit 0
# shellcheck source=review-findings.sh
. "$findings_lib"
if [ -f prd/project.md ] && grep -iqE 'review-loop:[[:space:]]*off' prd/project.md; then exit 0; fi

# Per-task off-switch (review is ON by default). The maintainer may exempt one task
# by placing a marker in the state dir, keyed to this worktree's path. It lives
# outside the worktree, so the agent working the task cannot create it to skip its
# own review. Set it with:  touch "${state_dir}/<key>.noreview"  (key = the
# worktree path with '/' replaced by '%').
wt_key="$(printf '%s' "$wt" | tr '/' '%')"
[ -f "${state_dir}/${wt_key}.noreview" ] && exit 0

# This worktree's own git dir (absolute, so the paths below are right from here),
# and the files the hook keeps there: the counted rounds, and the findings of
# the last run.
gitdir="$(git rev-parse --absolute-git-dir 2>/dev/null)" || exit 0
[ -n "$gitdir" ] || exit 0
blocks_file="${gitdir}/.web-xp-review-blocks"
out_file="${gitdir}/.web-xp-review-findings.json"

# Any in-scope app-code change in this worktree — tracked or new, test code
# excluded by the shared scope filter? Build the list through it into a temp file
# so a git failure is not read as "no changes".
changes_tmp="$(mktemp 2>/dev/null)" || exit 0
trap 'rm -f "$changes_tmp" 2>/dev/null' EXIT
{ git diff --name-only -z HEAD 2>/dev/null; git ls-files --others --exclude-standard -z 2>/dev/null; } \
  | bash "$scope_filter" > "$changes_tmp" 2>/dev/null

# No in-scope change: the last change was committed or discarded. The next
# change starts with no rounds counted and no previous findings.
if [ ! -s "$changes_tmp" ]; then
  rm -f "$blocks_file" "$out_file" 2>/dev/null
  exit 0
fi

# This turn wrote no app code: allow the stop. The uncommitted change is from an
# earlier turn or from the user. Claude Code versions that send no prompt_id
# cannot tell turns apart, so there the change is reviewed.
prompt="$(printf '%s' "$input" | jq -r '.prompt_id // empty' 2>/dev/null || true)"
if [ -n "$prompt" ] && [ -f "$turn_lib" ]; then
  # shellcheck source=review-turn.sh
  . "$turn_lib"
  turn_has_write "$session" "$prompt" "$wt" || exit 0
fi

# Every changed file has the content of a draft the staged-drafts loop reviewed:
# Codex reviewed it before the user saw it. Allow the stop.
if [ -f "$drafts_lib" ]; then
  # shellcheck source=review-drafts.sh
  . "$drafts_lib"
  drafts_all_reviewed "$wt" "$changes_tmp" && exit 0
fi

# Ask-user escape state. The marker is the agent's request to stop and ask the
# user about a finding that is the user's decision. code-loop.sh tells the agent
# when to create it.
ask_marker="${gitdir}/.web-xp-review-ask-user"
asks_file="${gitdir}/.web-xp-review-asks"

blocks="$(cat "$blocks_file" 2>/dev/null || echo 0)"
[ "$blocks" -ge 0 ] 2>/dev/null || blocks=0

# Tell the user the review ended with findings open, and allow the stop. Each
# open finding is shown in Codex's words, labeled with its kind.
#   $1 why the review ended
end_with_open_findings() {
  local open_list message
  open_list="$(findings_for_user "$out_file" | head -80)"
  message="Web XP: the review of this change ended: $1. The change is NOT reviewed clean. Open findings, in Codex's words:
${open_list}"
  jq -n --arg m "$message" '{systemMessage:$m}'
  exit 0
}

# Per-worktree lock, so two sessions do not run Codex on the same worktree at once.
# macOS has no flock; use an atomic mkdir. If the lock is held, allow this stop
# rather than trap it — the other run is already reviewing the same worktree.
lock_dir="${gitdir}/.web-xp-review.lock"
mkdir "$lock_dir" 2>/dev/null || exit 0

# Keep the last run's findings, to tell whether a finding comes back this run.
prev_findings="$(mktemp 2>/dev/null)" || { rmdir "$lock_dir" 2>/dev/null; exit 0; }
trap 'rmdir "$lock_dir" 2>/dev/null; rm -f "$changes_tmp" "$prev_findings" 2>/dev/null' EXIT
if [ -f "$out_file" ]; then
  cp "$out_file" "$prev_findings" 2>/dev/null || exit 0
else
  echo "[]" > "$prev_findings"
fi

# Run the review on THIS worktree, now, and judge the fresh result. Codex's
# streamed reasoning is kept out of the agent's turn (REVIEW_LOOP_VERBOSE=0); the
# findings go to a file in the git dir that this hook reads back.
REVIEW_LOOP_VERBOSE=0 REVIEW_LOOP_OUT="$out_file" bash "$loop" "$wt" >/dev/null 2>&1
loop_rc=$?

# A review that did not complete (non-zero exit: reviewer failed or returned
# nothing) is NEVER treated as clean. Only a completed run with zero findings
# lets the turn end.
count=-1
if [ "$loop_rc" -eq 0 ]; then
  count="$(jq 'length' "$out_file" 2>/dev/null || echo -1)"
fi

if [ "$loop_rc" -eq 0 ] && [ "$count" = "0" ]; then
  rm -f "$blocks_file" "$asks_file" "$ask_marker" "$out_file" 2>/dev/null
  exit 0
fi

# Round limit already reached on an earlier turn: this run reviewed the code as
# it is now, so the user sees only this run's findings, never an earlier run's.
# The count is kept, so later turns on the same change end the same way. It is
# cleared when the change comes back clean, or when it is committed or
# discarded.
if [ "$blocks" -ge "$findings_round_limit" ]; then
  if [ "$loop_rc" -ne 0 ]; then
    rm -f "$out_file" 2>/dev/null
    jq -n --arg m "Web XP: the review of this change ended at the round limit (${blocks} counted rounds), and the last review of the code as it is now did not complete (exit ${loop_rc}). The change is NOT reviewed clean, and Codex has no findings for this version." '{systemMessage:$m}'
    exit 0
  fi
  end_with_open_findings "the round limit (${blocks} counted rounds)"
fi

# Ask-user escape. When the review COMPLETED with findings and the agent has
# asked to consult the user (the marker is present), the marker is used up. It
# ends the turn only when the findings are ready for the user: at least one is a
# user decision, and none is a finding Claude can fix. Then the user sees each
# open finding, labeled with its kind. This never records a clean result: the
# next turn runs Codex again. The marker lives in the worktree, which is safe
# here because it cannot fake "clean" or skip the review.
marker_refused=0
if [ "$loop_rc" -eq 0 ] && [ -f "$ask_marker" ]; then
  rm -f "$ask_marker" 2>/dev/null
  if findings_ready_for_user "$out_file"; then
    asks="$(cat "$asks_file" 2>/dev/null || echo 0)"
    [ "$asks" -ge 0 ] 2>/dev/null || asks=0
    echo "$((asks + 1))" > "$asks_file" 2>/dev/null || true
    end_with_open_findings "Claude stopped to ask the user"
  fi
  marker_refused=1
fi

# Count the round when a finding from the last run came back, or when the
# review did not complete. If the counter cannot be saved, allow rather than
# block forever below the limit.
round_counts=0
if [ "$loop_rc" -ne 0 ]; then
  round_counts=1
elif [ "$(findings_returning "$prev_findings" "$out_file")" -gt 0 ]; then
  round_counts=1
fi
if [ "$round_counts" -eq 1 ]; then
  blocks=$((blocks + 1))
  echo "$blocks" > "$blocks_file" 2>/dev/null || exit 0
fi

# The round limit is reached on this run: end with the open findings.
if [ "$loop_rc" -eq 0 ] && [ "$blocks" -ge "$findings_round_limit" ]; then
  end_with_open_findings "the round limit (${blocks} counted rounds)"
fi

if [ "$loop_rc" -ne 0 ]; then
  reason="Codex review of ${wt} did not complete — the reviewer failed or returned nothing (exit ${loop_rc}). The change is NOT reviewed and NOT approved. Do not present it as reviewed. Check that the codex CLI works here, then let the gate try again, or ask the user."
else
  findings_list="$(findings_for_claude "$out_file" | head -80)"
  reason="Codex reviewed ${wt} and reported ${count} finding(s). The change is NOT approved. Counted rounds: ${blocks} of ${findings_round_limit}. A round counts only when a finding from the previous round comes back. Findings, each with Codex's proposed fix:
${findings_list}

Fix each finding, then try to finish again; the gate re-runs Codex. If you think a finding is wrong, write a concrete reason (a quote from the standard, or a test case) to the review-responses file at the worktree root (.web-xp-review-responses.md); Codex checks it next run. If you object to a proposed fix because of its cost, first look for a cheaper fix that meets the rule and apply it; if there is none, write the cost there as facts Codex can check (added files, network requests, bytes, or other code the fix changes). Any other reason does not count. A finding marked as a user decision is the user's to decide: when every open finding is a user decision, a dispute Codex could not refute, or a trade-off, create ${ask_marker} and finish, and the user sees the open findings. Editing the review state files does not bypass the gate; it runs Codex fresh every time."
  if [ "$marker_refused" -eq 1 ]; then
    reason="You created the ask-user marker, but it did not end the turn: it ends the turn only when an open finding is a user decision and no open finding is one you can fix. The marker was removed.

${reason}"
  fi
fi

jq -n --arg r "$reason" '{decision:"block", reason:$r}'
exit 0
