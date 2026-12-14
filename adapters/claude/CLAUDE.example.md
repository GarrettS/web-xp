<!-- BEGIN WEB-XP: managed block. Edit outside this block. Changes inside may be replaced by Web XP commands. -->

# Web XP Project Contract

Read this file first on every task.

<!-- web-xp-version: 02be06a -->

## On every session

If the task involves JS, HTML, or CSS, read `code-guidelines.md` and `code-philosophy.md` from your Web XP install before writing or reviewing code.

Apply the standard to the new code you write for the user's request. Do not refactor unrelated existing code unless the user asks. If you notice pre-existing Web XP violations outside the requested scope, ask whether to fix them now, list them, or leave them.

## Editorial Rules (ER)

`editorial-rules.md` in your Web XP install is the prose styleguide. Read it on demand and apply it to covered prose (its Scope lists what counts), including prose you draft for the user to use (e.g. "you can explain the code like this: …").

## Review Workflow Loop

Run the loop when it is enabled (`review-loop` is not `off` in the project overlay) and the `codex` CLI is available. Codex reviews your work before you present it to the user. The loop runs on uncommitted work; a commit does not trigger it, and the Stop hook runs the same review at turn end.

1. Run `bash ~/.web-xp/tools/code-loop.sh` to hand your uncommitted changes (`git diff HEAD`) to Codex.
2. For each finding Codex returns:
   - **If you agree** — fix it. The user approves the change through their normal approval flow.
   - **Else if you think it is wrong, or need to know how it is triggered** — write your reasoning to the review-responses file named in the loop's output; Codex reconsiders next round.
   - **Else** (its answer depends on the use-case or product intent) — do not decide alone: describe how it could happen by accident, stop and ask the user, record the decision in `prd/review-exclusions.md`, and ask the user to run `~/.web-xp/bin/web-xp-approve-exclusions` in their own terminal. Never approve exclusions yourself; never record a deferral, an issue, or a decision that does not exist.
3. Re-run the loop; while it still returns findings, repeat the handling above.
4. When it returns none, check your confidence:
   - **If you are confident the result meets the requirement** — present it.
   - **Else** (ambiguous requirement, contested finding, or a fix that may miss the intent) — stop and ask the user instead of presenting it as done.

## Before delivery or commit

1. Run `bash ~/.web-xp/bin/pre-commit-check.sh` — catches mechanical violations.
2. Review the diff against all applicable rules in `code-guidelines.md` from your Web XP install, including rules without automated checks.
3. Verify covered prose in the diff against the ER.

Correct violations introduced by the work before presenting it as complete. Required corrections are part of the authorized implementation.

## Claude Code

Use `/web-xp` to load the standards. Use `/web-xp-check` to audit the diff. Use `/web-xp-review` to review any code and, when explicitly asked or approved, apply fixes.

<!-- END WEB-XP -->
