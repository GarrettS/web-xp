# `finish.sh` and the worktree-finish gate

Two pieces that keep a task's worktree from outliving its task — the command that
ends a task cleanly, and the gate that stops new work landing in a finished one.

## The problem

A task gets its own worktree; when it ships, the worktree is meant to be removed.
By hand that is four steps — integrate the branch into the default branch, remove
the worktree, delete the branch, and (because a worktree cannot remove itself) run
them from the main checkout. So it gets skipped, the worktree lingers, and the next
task reuses it — mixing two tasks on one branch, or editing a branch that already
shipped. Reusing the worktree that is already there is the low-effort path, and
nothing fires when the agent takes it. A rule in a contract file is advisory; these
two make the right path cheap and the wrong path fail.

## `finish.sh` — end a task in one step

```bash
bash ~/.web-xp/tools/finish.sh [worktree]
```

With no argument it finishes the worktree you run it from. It operates from the
main checkout (whichever worktree holds the default branch), fast-forwards the
default branch to the task branch, removes the worktree, and deletes the branch.

It refuses rather than risk losing work, and never uses `--force`. It stops if the
worktree has uncommitted changes, if the default-branch checkout is not clean, or
if the default branch cannot fast-forward to the task branch (they diverged —
rebase the task branch onto the default branch, then re-run). Closing the task's
issue is project-specific and stays out of the command.

## The gate — block editing the default branch or a finished worktree

`worktree-finish-gate.sh` is a Claude Code PreToolUse hook on the file-editing
tools (`Edit|Write|MultiEdit|NotebookEdit`). It blocks an edit in two cases. First,
an edit **on the default branch itself** — the default branch only takes finished
work, so new work belongs on a task branch in its own worktree. Second, an edit in a
worktree whose branch is **already contained in the default branch** while the
default branch has **moved past it** — the task shipped and the worktree should have
been removed, so the edit is new work on a finished worktree. Either way it tells the
agent to start the task in a fresh worktree, and for the finished-worktree case to
run `finish.sh` first.

It does not block an in-progress branch (it has commits the default branch lacks) or
a fresh branch at the default branch's tip (the default is not ahead of it). On any
uncertainty — a non-git path, a detached HEAD, a missing default branch — it allows
the edit (fail-safe). The block is a PreToolUse exit code `2` with the reason on
stderr.

`install.sh` registers it in `~/.claude/settings.json` (idempotent, backing the
file up first; it prints a manual note when `jq` is absent), and `uninstall.sh`
removes it.

## Limitation

The gate's tell is "branch contained in the default branch, and the default branch
is ahead." A worktree finished by a fast-forward where the default branch has not
since moved sits exactly at the default branch's tip and reads as a fresh branch,
so the gate does not fire there. `finish.sh` is what prevents that case — it
removes the worktree on finish, so there is none left to reuse.
