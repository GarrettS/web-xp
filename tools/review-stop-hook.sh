#!/usr/bin/env bash
#
# review-stop-hook.sh — Claude Code Stop hook for the Web XP code review.
#
# When Claude tries to finish a turn, this hook RUNS the review itself and judges
# the fresh result. It does not ask Claude to run the review, and it does not read
# any on-disk "already reviewed" state to decide — the agent can write those files,
# so trusting them lets the agent skip or fake the review. The only way the turn
# ends is a Codex run, started by this hook, that comes back with zero findings.
#
# What it does, in the worktree this session is editing:
#   1. If the worktree has no uncommitted in-scope code change, allow the stop.
#   2. If this task is marked exempt (a per-task off-switch the maintainer sets,
#      kept outside the worktree so the agent cannot set it), allow the stop.
#   3. Otherwise run code-loop.sh (Codex) on the worktree, now, and wait:
#        - completed with zero findings  -> allow the stop.
#        - findings, or the review failed -> block, with the findings in the
#          message, so Claude fixes them and tries again.
#   4. A hard cap allows the stop after several blocks on one change, so a genuine
#      failure never traps the turn forever.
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
# `dirname`): the scope filter and the review runner. code-loop.sh uses the same
# scope filter, so the hook and the run agree on which files are in scope.
script_dir="$(cd "${0%/*}" 2>/dev/null && pwd)"
scope_filter="${script_dir}/review-scope.sh"
loop="${script_dir}/code-loop.sh"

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
if [ -f prd/project.md ] && grep -iqE 'review-loop:[[:space:]]*off' prd/project.md; then exit 0; fi

# Per-task off-switch (review is ON by default). The maintainer may exempt one task
# by placing a marker in the state dir, keyed to this worktree's path. It lives
# outside the worktree, so the agent working the task cannot create it to skip its
# own review. Set it with:  touch "${state_dir}/<key>.noreview"  (key = the
# worktree path with '/' replaced by '%').
wt_key="$(printf '%s' "$wt" | tr '/' '%')"
[ -f "${state_dir}/${wt_key}.noreview" ] && exit 0

# Any in-scope app-code change in this worktree — tracked or new, test code
# excluded by the shared scope filter? Build the list through it into a temp file
# so a git failure is not read as "no changes". Empty list, nothing to gate on.
changes_tmp="$(mktemp 2>/dev/null)" || exit 0
{ git diff --name-only -z HEAD 2>/dev/null; git ls-files --others --exclude-standard -z 2>/dev/null; } \
  | bash "$scope_filter" > "$changes_tmp" 2>/dev/null
have_code=0
[ -s "$changes_tmp" ] && have_code=1
rm -f "$changes_tmp" 2>/dev/null
[ "$have_code" -eq 1 ] || exit 0

# This worktree's own git dir (absolute, so the paths below are right from here).
gitdir="$(git rev-parse --absolute-git-dir 2>/dev/null)" || exit 0
[ -n "$gitdir" ] || exit 0
blocks_file="${gitdir}/.web-xp-review-blocks"
out_file="${gitdir}/.web-xp-review-findings.json"
# Ask-user escape state. The marker is the agent's request to stop and ask the
# user about a finding the gate cannot settle (a product-intent question). code-loop.sh
# tells the agent to create this marker — this hook honors it below, so the agent
# can consult the user at once rather than burning review rounds up to the cap.
ask_marker="${gitdir}/.web-xp-review-ask-user"
asks_file="${gitdir}/.web-xp-review-asks"

blocks="$(cat "$blocks_file" 2>/dev/null || echo 0)"
[ "$blocks" -ge 0 ] 2>/dev/null || blocks=0

# Hard safety: never trap the turn past a few review rounds on one change. When
# the cap is reached, hand off to the user instead of allowing in silence —
# surface the open findings from the last run so they are not lost, then allow
# the stop.
if [ "$blocks" -ge 3 ]; then
  remaining="$(jq -r '.[] | "  - \(.file):\(.line) [\(.rule)] \(.problem)"' "$out_file" 2>/dev/null | head -40)"
  rm -f "$blocks_file" 2>/dev/null
  if [ -n "$remaining" ]; then
    handoff="Codex did not come back clean after 3 review rounds on this change, so the gate is handing off rather than looping further. Open findings from the last run:
${remaining}

Decide each one with the user: fix it, or, if the user decides it is out of scope, write their decision in prd/review-exclusions.md and ask them to run ~/.web-xp/bin/web-xp-approve-exclusions in their own terminal. The gate reviews again on the next turn."
    jq -n --arg m "$handoff" '{systemMessage:$m}'
  fi
  exit 0
fi

# Per-worktree lock, so two sessions do not run Codex on the same worktree at once.
# macOS has no flock; use an atomic mkdir. If the lock is held, allow this stop
# rather than trap it — the other run is already reviewing the same worktree.
lock_dir="${gitdir}/.web-xp-review.lock"
mkdir "$lock_dir" 2>/dev/null || exit 0
trap 'rmdir "$lock_dir" 2>/dev/null' EXIT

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
  rm -f "$blocks_file" "$asks_file" "$ask_marker" 2>/dev/null
  exit 0
fi

# Ask-user escape. When the review COMPLETED with findings and the agent has asked
# to consult the user (the marker is present), let this turn end once so the agent
# can surface the open findings and ask — without first burning review rounds up to
# the cap. Consume the marker (one request per use) and count it. This never records
# a clean result: the findings stay open, so the next turn runs Codex again and
# blocks unless the user has acted (approved an exclusion, or the agent fixed it). It
# applies only to a COMPLETED review with real findings, never a failed run. The
# marker lives in the worktree, which is safe here because — unlike the review
# off-switch — it cannot fake "clean" or skip the review; it only buys one turn-end
# with the findings open and visible, and it cannot loop on its own, since ending the
# turn hands control to the user.
if [ "$loop_rc" -eq 0 ] && [ -f "$ask_marker" ]; then
  rm -f "$ask_marker" 2>/dev/null
  asks="$(cat "$asks_file" 2>/dev/null || echo 0)"
  [ "$asks" -ge 0 ] 2>/dev/null || asks=0
  echo "$((asks + 1))" > "$asks_file" 2>/dev/null || true
  exit 0
fi

# Block. Count it; if the counter cannot be saved, allow rather than block forever
# below the cap.
blocks=$((blocks + 1))
echo "$blocks" > "$blocks_file" 2>/dev/null || exit 0

if [ "$loop_rc" -ne 0 ]; then
  reason="Codex review of ${wt} did not complete — the reviewer failed or returned nothing (exit ${loop_rc}). The change is NOT reviewed and NOT approved. Do not present it as reviewed. Check that the codex CLI works here, then let the gate try again, or ask the user."
else
  findings_list="$(jq -r '.[] | "  - \(.file):\(.line) [\(.rule)] \(.problem)"' "$out_file" 2>/dev/null | head -40)"
  reason="Codex reviewed ${wt} and reported ${count} finding(s). The change is NOT approved, and you cannot finish until Codex returns clean. Findings:
${findings_list}

Fix the ones you agree with, then try to finish again — the gate re-runs Codex. For a finding whose answer depends on the use-case or product intent, write the user's decision in prd/review-exclusions.md and ask them to run ~/.web-xp/bin/web-xp-approve-exclusions in their own terminal (Codex treats the entry as a decision only once they approve it). If you need to stop this turn to ask the user, create ${ask_marker} and finish — the gate lets the turn end once, with the findings left open. Editing the review state files does not bypass the gate; it runs Codex fresh every time."
fi

jq -n --arg r "$reason" '{decision:"block", reason:$r}'
exit 0
