#!/usr/bin/env bash
#
# worktree-finish-gate.sh — Claude Code PreToolUse hook.
#
# Blocks a file edit in two cases, so new work lands on its own task branch in its
# own worktree, never on the default branch and never on a worktree whose task has
# shipped:
#
#   1. The edit is on the default branch itself. The default branch only takes
#      finished work; new work belongs on a task branch. Make a worktree first.
#   2. The edit is in a worktree whose branch is fully contained in the default
#      branch AND the default branch has moved past it. The task merged and the
#      worktree should have been removed, so a new edit here is new work on a
#      finished worktree. Finish it, then start the new task in a fresh worktree.
#
# What it does NOT block: an in-progress branch (it has commits the default branch
# lacks, so it is not contained) and a fresh branch at the default branch's tip (the
# default is not ahead of it).
#
# Fail-safe: on any missing field, non-git path, detached HEAD, or uncertainty it
# exits 0 and allows the edit. It only ever blocks on a clear default-branch edit or
# a clear shipped-and-stale branch. The block is a PreToolUse exit code 2 with the
# reason on stderr.
#
set -uo pipefail

command -v jq >/dev/null 2>&1 || exit 0
input="$(cat 2>/dev/null || true)"
[ -n "$input" ] || exit 0

tool="$(printf '%s' "$input" | jq -r '.tool_name // empty' 2>/dev/null || true)"
case "$tool" in Edit|Write|MultiEdit|NotebookEdit) ;; *) exit 0 ;; esac
file="$(printf '%s' "$input" | jq -r '.tool_input.file_path // .tool_input.notebook_path // empty' 2>/dev/null || true)"
[ -n "$file" ] || exit 0

# The worktree holding the edited file, and the branch it is on. dirname first,
# because the path is a file. A detached HEAD has no branch — allow.
dir="$(cd "$(dirname "$file")" 2>/dev/null && pwd)" || exit 0
branch="$(git -C "$dir" symbolic-ref --short HEAD 2>/dev/null || true)"
[ -n "$branch" ] || exit 0

# The default branch: the remote's, else main, else master.
default="$(git -C "$dir" symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null | sed 's#^origin/##')"
if [ -z "$default" ]; then
  for d in main master; do
    if git -C "$dir" show-ref --verify --quiet "refs/heads/$d"; then default="$d"; break; fi
  done
fi
[ -n "$default" ] || exit 0

# On the default branch: new work does not belong here. Block and say how to start a
# task worktree.
if [ "$branch" = "$default" ]; then
  cat >&2 <<EOF
This is the default branch '${branch}' — do not edit here. The default branch only takes finished work; new work goes on its own branch in its own worktree.

Start the task in a fresh worktree:
  git worktree add ../<name> -b <name> ${default}
EOF
  exit 2
fi

# Not the default branch. Shipped and stale: the branch is fully contained in the
# default branch (no commits the default lacks), AND the default branch is strictly
# ahead of it.
git -C "$dir" merge-base --is-ancestor "refs/heads/$branch" "refs/heads/$default" 2>/dev/null || exit 0
ahead="$(git -C "$dir" rev-list --count "refs/heads/$branch..refs/heads/$default" 2>/dev/null || echo 0)"
[ "$ahead" -gt 0 ] 2>/dev/null || exit 0

cat >&2 <<EOF
This worktree is finished — do not edit here. Its branch '${branch}' is already in '${default}', and '${default}' has moved past it, so the task shipped and this worktree should have been removed. Editing here puts new work onto a shipped branch.

Finish this one, then start the new task in a fresh worktree:
  bash ~/.web-xp/tools/finish.sh "${dir}"
  git worktree add ../<name> -b <name> ${default}
EOF
exit 2
