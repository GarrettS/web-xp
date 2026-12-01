#!/usr/bin/env bash
#
# review-task.sh — turn the Codex review off or on for THIS task.
#
# The review is on by default. This sets a per-task off-switch: a marker in
# ~/.web-xp/state, keyed to the task's worktree path. The marker lives outside the
# worktree, so an agent working the task cannot create it to skip its own review —
# only the person running this command can.
#
# Run it from inside the task's folder:
#   review-task.sh off      # exempt this task from review
#   review-task.sh on       # put review back on for this task
#   review-task.sh status   # show the current setting (default)
#
set -uo pipefail

state_dir="${WEB_XP_STATE_DIR:-$HOME/.web-xp/state}"
top="$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "not in a git worktree"; exit 1; }
key="$(printf '%s' "$top" | tr '/' '%')"
marker="${state_dir}/${key}.noreview"

case "${1:-status}" in
  off)
    mkdir -p "$state_dir" 2>/dev/null || { echo "cannot write state dir: $state_dir"; exit 1; }
    : > "$marker" || { echo "cannot set the off-switch: $marker"; exit 1; }
    echo "review OFF for this task: $top"
    ;;
  on)
    rm -f "$marker"
    echo "review ON for this task: $top"
    ;;
  status)
    if [ -f "$marker" ]; then echo "review is OFF for this task: $top"; else echo "review is ON for this task: $top"; fi
    ;;
  *)
    echo "usage: review-task.sh off|on|status"
    exit 2
    ;;
esac
