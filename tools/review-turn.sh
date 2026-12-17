# review-turn.sh — which turn wrote app code.
#
# Sourced by review-touch-hook.sh and review-bash-hook.sh, which record a write,
# and by review-stop-hook.sh, which reviews only a turn that has one.
#
# A turn is one user message and the work Claude does for it. Claude Code gives
# every hook the message's id (prompt_id). The record is one file per session in
# the state dir, <session>.wrote, with one line per turn and worktree:
#   <prompt_id> <worktree>
# A later message has a different id, so it never matches an earlier turn's
# line, even when the user interrupted that turn.

turn_record_file() {
  printf '%s/%s.wrote' "${WEB_XP_STATE_DIR:-$HOME/.web-xp/state}" "$1"
}

# Succeeds when the turn has a recorded write in the worktree.
#   $1 session id, $2 prompt id, $3 worktree
turn_has_write() {
  grep -Fxq -- "$2 $3" "$(turn_record_file "$1")" 2>/dev/null
}

# Record that the turn wrote app code in the worktree. Without a prompt id there
# is no turn to name, so nothing is recorded.
#   $1 session id, $2 prompt id, $3 worktree
turn_record_write() {
  local record
  [ -n "$1" ] && [ -n "$2" ] && [ -n "$3" ] || return 0
  turn_has_write "$1" "$2" "$3" && return 0
  record="$(turn_record_file "$1")"
  mkdir -p "${record%/*}" 2>/dev/null || return 0
  printf '%s %s\n' "$2" "$3" >> "$record" 2>/dev/null || true
}
