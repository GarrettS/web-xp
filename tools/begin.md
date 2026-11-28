# `begin.sh` — start a task without duplicating one

The start-side mirror of `finish.sh` (see `tools/finish.md`): begin a task in a
fresh worktree, after checking it is not already begun. Together they bracket the
task — begin with the duplicate check, finish with the cleanup.

## The check

A task's branch is named for its issue, so before creating a worktree `begin.sh`
checks every branch and worktree for the issue id. A match means someone already
started this task; `begin.sh` surfaces it and stops, rather than spawn a second
worktree and a second branch for one task. Checking the open branches before
starting is advisory and gets skipped; folding the check into the act of beginning
makes it automatic.

## Usage

```bash
bash ~/.web-xp/tools/begin.sh <issue-id> <branch> [base]
```

`<issue-id>` is the tracker id the branch is named for (e.g. `GAR-42`); `<branch>`
is the full branch name (e.g. `fix/GAR-42-calendar`); `[base]` defaults to the
default branch. It creates the worktree alongside the repo, named for the branch's
leaf (`../<repo>-<leaf>`). Pass `--new` in place of `[base]` to create anyway when
a match is a genuinely separate task.

On a match it prints the matching branches and worktrees and exits non-zero. It
needs an issue id and a branch, and refuses outside a git repository.
