---
name: web-xp
description: 'Activate when explicitly invoked by name. Auto-activate only if a Web XP project contract (`AGENTS.md`, `CLAUDE.md`, or `CODEX.md`) exists in the project.'
---

# Web XP — Load Session Constraints

<!-- DO NOT EDIT — built from /adapters/shared-base/skills/web-xp.md + Claude bindings. -->

## Claude bindings

- Read `${CLAUDE_SKILL_DIR}/../code-guidelines.md`.
- Read `${CLAUDE_SKILL_DIR}/../code-philosophy.md`.
- Treat `/web-xp` as the Claude capability surface.

## Shared capability

## Purpose

Load the Web XP standard into the current session before writing or reviewing code.

## Activation

Activate when explicitly invoked by name. Auto-activate only if a Web XP project contract (`AGENTS.md`, `CLAUDE.md`, or `CODEX.md`) exists in the project.

## How to think when designing and writing code

- When naming: what role does this play?
- When entering async: cancel competing work first. Who owns this turn?
- When a completion fires: what is current state now?
- When proposing a pattern: does correct design prevent this problem?

These are not review checks. They are the lens you design through.

## Procedure

1. Read `code-guidelines.md`.
2. Read `code-philosophy.md`.
3. Apply the standard as constraints for the rest of the session.

The installed standard is current as of the Web XP clone's HEAD; `.web-xp-install-info` beside the installed standard records the exact commit and date. Do not judge the standard's age from `WEB_XP_VERSION` — it is a release label, not a content date.

## Working summary

### Design Principles

- **Fail-Safe** — every failure resolves to a defined safe outcome. No unhandled exceptions, no silent failure paths.
- **Ubiquitous Language** — variables, class names, CSS selectors, function names use domain terms, not programmer shorthand.
- **Module Cohesion** — each module owns one domain concept. No junk-drawer names (`utils.js`, `helpers.js`).
- **Minimize Traversal Scope** — address elements directly when the reference is known. Do not scan broader than necessary.
- **DOM-Light** — favor source HTML over JS-generated markup. Use native elements first.
- **Design Tokens** — repeated CSS values are custom properties on `:root`, named by role.

### Patterns

Event Delegation, Active Object, Shared Key, Ancestor Class, Dispatch Table, CSS over JS, `hidden` attribute, Extract Shared Logic, Template and cloneNode, Decompose Conditional.

For full pattern definitions, read `code-guidelines.md`. For reasoning and examples, read `code-philosophy.md`.

## Session behavior

- Evaluate all code written or reviewed against these constraints.
- Flag violations by pattern name.
- When proposing code, follow the patterns for the new code you write.
- Do not refactor existing code beyond the user's request just to make it conform to Web XP.
- If you notice pre-existing violations outside the requested scope, ask whether to fix them now, list them, or leave them.
- Use `code-philosophy.md` to explain reasoning, not to invent rules.
- When the standards conflict with a request, state the tension and ask.
- Before delivery or commit, run the adapter's Web XP pre-commit check command and follow the project contract's completion requirements.
- **Work on a task branch, not the default branch** — do each task on its own branch in its own worktree, made from the default branch. Start it with `bash ~/.web-xp/tools/begin.sh <issue-id> <branch>` — it creates the worktree off the default branch after checking the task is not already begun. Do not edit files on the default branch itself; it only takes finished work. When a task ships, finish its worktree with `bash ~/.web-xp/tools/finish.sh` — it integrates the branch, removes the worktree, and deletes the branch — then begin the next task in a fresh one. Do not reuse a worktree whose task already shipped. A PreToolUse hook enforces this when installed. See `~/.web-xp/tools/begin.md` and `~/.web-xp/tools/finish.md`.
- **Review Workflow Loop** — when `review-loop` is not `off` in the project overlay (`prd/project.md`) and `codex` is available, run it before presenting your work:
  1. `bash ~/.web-xp/tools/code-loop.sh` — hand your uncommitted changes (`git diff HEAD`) to Codex.
  2. Per finding: fix it if you agree (the user approves as usual); or dispute it / ask how it is triggered by writing to the review-responses file the loop names; or, if the answer depends on the use-case, describe how it could happen by accident, stop and ask the user, record the decision in `prd/review-exclusions.md`, and ask the user to run `~/.web-xp/bin/web-xp-approve-exclusions` in their own terminal. Never approve exclusions yourself; never record a deferral, an issue, or a decision that does not exist.
  3. Re-run; repeat the per-finding handling until Codex returns none.
  4. Exit when Codex is clean and you are confident (present it), or when your confidence is not high enough (stop and ask the user).

  Converge with Codex, not the user. Codex is your interim reviewer each round; the user is the final reviewer, who arbitrates only the findings that turn on the use-case or product intent. Do not present intermediate edits to the user for review or narrate each change to them — run the loop to a clean result, then present.

  A Stop hook enforces this when installed. See `~/.web-xp/tools/code-loop.md`.
