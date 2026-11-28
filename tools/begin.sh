#!/usr/bin/env bash
#
# begin.sh — begin a task in a fresh worktree, after checking it is not already
# begun.
#
# A task's branch is named for its issue, so before creating a worktree this checks
# every branch and worktree for the issue id. A match means the task is already
# started; begin surfaces it and stops, rather than spawn a duplicate worktree and
# a second branch for one task. With nothing found, it creates the named worktree
# off the default branch.
#
# Usage:
#   begin.sh <issue-id> <branch> [base]
# <issue-id> is the tracker id the branch is named for (e.g. GAR-42); <branch> is
# the full branch name (e.g. fix/GAR-42-calendar); [base] defaults to the default
# branch. Pass --new in place of [base] to create anyway when a match is a
# genuinely separate task.
#
set -uo pipefail

issue="${1:-}"; branch="${2:-}"; base="${3:-}"
[ -n "$issue" ] && [ -n "$branch" ] || { echo "usage: begin.sh <issue-id> <branch> [base]"; exit 2; }

force=0
[ "$base" = "--new" ] && { force=1; base=""; }

git rev-parse --is-inside-work-tree >/dev/null 2>&1 || { echo "begin: not inside a git repository"; exit 2; }

# The default branch, unless a base is given. Prefer the remote's, then main, then master.
if [ -z "$base" ]; then
  base="$(git symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null | sed 's#^origin/##')"
  if [ -z "$base" ]; then
    for d in main master; do if git show-ref --verify --quiet "refs/heads/$d"; then base="$d"; break; fi; done
  fi
fi
[ -n "$base" ] || { echo "begin: cannot find the default branch (main/master); pass one explicitly"; exit 2; }

# Already begun? Any branch or worktree whose name carries the issue id — because
# the task's branch is named for the issue.
if [ "$force" -ne 1 ]; then
  branches="$(git branch --format='%(refname:short)' 2>/dev/null | grep -iF "$issue" || true)"
  worktrees="$(git worktree list 2>/dev/null | grep -iF "$issue" || true)"
  if [ -n "${branches}${worktrees}" ]; then
    echo "begin: task ${issue} looks already begun — resume it, or re-run with --new if this is a separate task:"
    [ -n "$branches" ] && printf '%s\n' "$branches" | sed 's/^/  branch: /'
    [ -n "$worktrees" ] && printf '%s\n' "$worktrees" | sed 's/^/  worktree: /'
    exit 1
  fi
fi

# Create the worktree alongside the repo, named for the branch's leaf.
repo="$(basename "$(git rev-parse --show-toplevel)")"
leaf="${branch##*/}"
wt="../${repo}-${leaf}"
git worktree add "$wt" -b "$branch" "$base" \
  || { echo "begin: could not create ${wt} on ${branch} (branch exists, or the path is in use?)"; exit 2; }
echo "begin: created ${wt} on ${branch} (off ${base})"
