#!/usr/bin/env bash
#
# review-touch-hook.sh — Claude Code PostToolUse hook.
#
# After each file edit, it records which worktree this session is editing, so
# the Stop hook can review THAT worktree and not another agent's. The record is
# one file per session id (session-scoped). It is never a single shared file:
# two agents editing two worktrees at once each write their own slot, so they
# cannot clobber each other.
#
# This does not tie a worktree to a session. The worktree's review state lives
# in the worktree's own git dir. This file only answers "where is session X
# editing right now", which the Stop hook needs to pick the right worktree.
#
# When the edited file is app code (review-scope.sh), it also records that this
# turn wrote code (review-turn.sh). The Stop hook reviews only such a turn.
#
# Fail-safe: on any missing field or error it records nothing and exits 0. It
# never blocks a tool.
#
set -uo pipefail

script_dir="$(cd "${0%/*}" 2>/dev/null && pwd)"
scope_filter="${script_dir}/review-scope.sh"
turn_lib="${script_dir}/review-turn.sh"
[ -f "$turn_lib" ] || exit 0
# shellcheck source=review-turn.sh
. "$turn_lib"

# jq parses the hook input; without it there is nothing to do.
command -v jq >/dev/null 2>&1 || exit 0

input="$(cat 2>/dev/null || true)"
[ -n "$input" ] || exit 0

session="$(printf '%s' "$input" | jq -r '.session_id // empty' 2>/dev/null || true)"
prompt="$(printf '%s' "$input" | jq -r '.prompt_id // empty' 2>/dev/null || true)"
tool="$(printf '%s' "$input" | jq -r '.tool_name // empty' 2>/dev/null || true)"
file="$(printf '%s' "$input" | jq -r '.tool_input.file_path // .tool_input.notebook_path // empty' 2>/dev/null || true)"

[ -n "$session" ] || exit 0
[ -n "$file" ] || exit 0

# Only the file-editing tools carry a path worth recording.
case "$tool" in
  Edit|Write|MultiEdit|NotebookEdit) ;;
  *) exit 0 ;;
esac

state_dir="${WEB_XP_STATE_DIR:-$HOME/.web-xp/state}"
record="${state_dir}/${session}.wt"

# Fast path, so the common edit stays cheap. If the edited file is already under
# the worktree recorded for this session, and this turn already has a recorded
# write there, both records are current: no git call, no write. The quoting keeps the recorded path literal in the pattern; the trailing /* is the
# only wildcard.
prev="$(cat "$record" 2>/dev/null || true)"
if [ -n "$prev" ]; then
  case "$file" in
    "$prev"/*) turn_has_write "$session" "$prompt" "$prev" && exit 0 ;;
  esac
fi

# The worktree that holds the edited file. dirname first, because the path is a
# file, not a directory. If it is not inside a git worktree, record nothing.
# pwd -P resolves symlinks, as git does, so the file's path starts with the root.
dir="$(cd "$(dirname "$file")" 2>/dev/null && pwd -P)" || exit 0
wt="$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null || true)"
[ -n "$wt" ] || exit 0

# Per-session record, named by session id so concurrent sessions never share a
# slot. Rewritten only when the session's worktree changes.
mkdir -p "$state_dir" 2>/dev/null || exit 0
[ "$wt" = "$prev" ] || printf '%s\n' "$wt" > "$record" 2>/dev/null || true

# An edit of app code: record the write for this turn.
rel="${dir}/${file##*/}"
rel="${rel#"$wt"/}"
kept="$(printf '%s\0' "$rel" | (cd "$wt" && bash "$scope_filter") 2>/dev/null | tr -d '\0')"
[ -n "$kept" ] && turn_record_write "$session" "$prompt" "$wt"

exit 0
