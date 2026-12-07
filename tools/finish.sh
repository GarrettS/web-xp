#!/usr/bin/env bash
#
# finish.sh — finish a task's worktree in one step.
#
# A task's worktree is meant to be removed when the task ships. By hand that is
# four steps — integrate the branch into the default branch, remove the worktree,
# delete the branch, and (because a worktree cannot remove itself) run them from
# the main checkout — so it gets skipped, and the next task reuses the stale
# worktree. This runs the four steps as one.
#
# Usage:
#   finish.sh [worktree]
# With no argument it finishes the worktree you run it from. It operates from the
# main checkout (whichever worktree holds the default branch), because a worktree
# cannot remove itself.
#
# It refuses rather than risk losing work, and never uses --force. It stops if the
# worktree has uncommitted changes, if the default-branch checkout is not clean,
# or if the default branch cannot fast-forward to the task branch (they diverged —
# reconcile first). It also stops if the branch changes the review-exclusions
# ledger and the user has not approved that version (review-exclusions.sh).
#
set -uo pipefail

# The approval check for the review-exclusions ledger, shared with code-loop.sh.
exclusions_lib="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)/review-exclusions.sh"
[ -f "$exclusions_lib" ] || { echo "finish: missing ${exclusions_lib} (reinstall)"; exit 2; }
# shellcheck source=review-exclusions.sh
. "$exclusions_lib"

# The worktree to finish: the argument, or the current directory.
want="${1:-$PWD}"
target="$(cd "$want" 2>/dev/null && git rev-parse --show-toplevel 2>/dev/null)" \
  || { echo "finish: not inside a git worktree: ${want}"; exit 2; }

# The branch the worktree is on.
branch="$(git -C "$target" symbolic-ref --short HEAD 2>/dev/null)" \
  || { echo "finish: ${target} is not on a branch (detached HEAD); nothing to finish"; exit 2; }

# The default branch — where finished work integrates. Prefer the remote's
# default; fall back to main, then master.
default="$(git -C "$target" symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null | sed 's#^origin/##')"
if [ -z "$default" ]; then
  for d in main master; do
    if git -C "$target" show-ref --verify --quiet "refs/heads/$d"; then default="$d"; break; fi
  done
fi
[ -n "$default" ] || { echo "finish: cannot find the default branch (main/master)"; exit 2; }
[ "$branch" != "$default" ] || { echo "finish: ${target} is on ${default}; that is the main checkout, not a task worktree"; exit 2; }

# The worktree must have no uncommitted work — finishing integrates committed work
# only, and discards nothing.
if ! { git -C "$target" diff --quiet && git -C "$target" diff --cached --quiet; }; then
  echo "finish: ${target} has uncommitted changes; commit or discard them first"
  exit 2
fi

# A ledger change merges only once the user has approved that version. The
# agent can write the ledger, and the reviewer obeys it, so an unapproved entry
# would let the agent switch off review of its own code. A branch that leaves the
# ledger alone, or deletes it, needs no approval.
if ! git -C "$target" diff --quiet "${default}...HEAD" -- "$exclusions_ledger" 2>/dev/null \
  && [ -f "${target}/${exclusions_ledger}" ] \
  && ! exclusions_is_approved "$target"; then
  echo "finish: ${branch} changes ${exclusions_ledger}, and the user has not approved that version."
  echo "Show the user the change (git -C ${target} diff ${default}...HEAD -- ${exclusions_ledger})"
  echo "and ask them to run ~/.web-xp/bin/web-xp-approve-exclusions ${target} in their own terminal, then re-run."
  exit 2
fi

# The main checkout: the worktree that holds the default branch. The merge and the
# removal run from there, because a worktree cannot remove itself.
main_wt="$(git -C "$target" worktree list --porcelain 2>/dev/null \
  | awk -v b="branch refs/heads/$default" '/^worktree /{wt=substr($0,10)} $0==b{print wt; exit}')"
[ -n "$main_wt" ] || { echo "finish: no checkout is on ${default}; check out ${default} in the main worktree first"; exit 2; }

# The default-branch checkout must be clean to receive the merge.
if ! { git -C "$main_wt" diff --quiet && git -C "$main_wt" diff --cached --quiet; }; then
  echo "finish: the ${default} checkout (${main_wt}) has uncommitted changes; clean it first"
  exit 2
fi

# Integrate by fast-forward only. If ${default} cannot fast-forward to ${branch}
# the two diverged, and merging here could surprise; stop and let the user
# reconcile. When ${branch} is already in ${default}, this is a no-op (up to date),
# which is correct — the worktree still gets removed below.
if ! git -C "$main_wt" merge --ff-only "$branch" >/dev/null 2>&1; then
  echo "finish: ${default} cannot fast-forward to ${branch} (they diverged); rebase ${branch} onto ${default}, then re-run"
  exit 2
fi

# Remove the worktree, then delete the branch. git branch -d refuses an unmerged
# branch; by here ${branch} is in ${default}, so it succeeds.
git -C "$main_wt" worktree remove "$target" \
  || { echo "finish: could not remove ${target} (uncommitted or locked?)"; exit 2; }
git -C "$main_wt" branch -d "$branch" \
  || { echo "finish: integrated ${branch} and removed the worktree, but could not delete the branch ${branch}"; exit 1; }

echo "finish: integrated ${branch} into ${default}, removed ${target}, deleted ${branch}"
