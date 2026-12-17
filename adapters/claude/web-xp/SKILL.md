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
- **Review Workflow Loop** — when `review-loop` is not `off` in the project overlay (`prd/project.md`) and `codex` is available, Codex reviews each change before the user sees it:
  1. Send the Write or Edit calls for every file of the change. A hook stages each one as a draft in `.web-xp-drafts/` and blocks the call with a message that it is staged; that is the normal first step, not a failure.
  2. `bash ~/.web-xp/tools/code-loop.sh --drafts` — hand the staged drafts, with your uncommitted changes, to Codex. It first runs `pre-commit-check` on the drafts; while that reports problems, Codex does not run, and you fix what it reports.
  3. Per finding (each comes with Codex's proposed fix): fix it with a new Write or Edit (it applies to the staged draft); or, if you can show it is wrong, write a concrete reason (a quote from the standard, or a concrete case) to the review-responses file the loop names, and Codex checks it next round; or, if you object to the fix's cost, first apply a cheaper fix that meets the rule if there is one, and otherwise write the cost there as facts Codex can check (added files, network requests, bytes, other code the fix changes); or, if Codex marked it as a user decision, ask the user with the ask-user marker once every open finding is a user decision, a dispute Codex could not refute, or a trade-off, record the decision in `prd/review-exclusions.md`, and ask the user to run `~/.web-xp/bin/web-xp-approve-exclusions` in their own terminal. Never approve exclusions yourself; never record a deferral, an issue, or a decision that does not exist. A finding you can fix never goes to the user before the round limit.
  4. Re-run until the loop ends: no findings, the ask-user marker for a user decision, or the round limit of three counted rounds per change. A round counts only when a finding from the previous round comes back. A user message or a new turn does not reset the count.
  5. Apply each draft: one Edit against the file on disk for an existing file, or one Write for a new file, whose result equals the draft. The user sees each call in the normal permission prompt, with any open findings.
  6. Present when you are confident the result meets the requirement; otherwise stop and ask the user.

  Converge with Codex, not the user. Codex is your interim reviewer each round; the user is the final reviewer, who arbitrates only the findings that turn on the use-case or product intent. Do not present intermediate edits to the user for review or narrate each change to them — run the loop to its end, then apply and present.

  Hooks enforce this when installed: the staging hook on Write and Edit, a Bash hook that reports a command that changes app code, and a Stop hook that reviews unreviewed uncommitted changes at the end of a turn that wrote app code. See `~/.web-xp/tools/code-loop.md`.
