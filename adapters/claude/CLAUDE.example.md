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

Run the loop when it is enabled (`review-loop` is not `off` in the project overlay) and the `codex` CLI is available. Codex reviews each change before the user sees it: a hook stages each Write or Edit to app code as a draft, Codex reviews the staged drafts together, and you apply them when the loop ends.

1. Send the Write or Edit calls for every file of the change. The hook saves each one as a draft in `.web-xp-drafts/` and blocks the call with a message that it is staged. A staged call is the normal first step, not a failure.
2. Run `bash ~/.web-xp/tools/code-loop.sh --drafts` to hand the staged drafts, with your uncommitted changes, to Codex. It first runs `pre-commit-check` on the drafts. If that reports problems, Codex does not run: fix what it reports and run the loop again.
3. Each finding comes with Codex's proposed fix. For each finding:
   - **If Codex marked it as a user decision** (its answer depends on the use-case or product intent) — do not decide alone. When every open finding is a user decision, a dispute Codex could not refute, or a trade-off, create the ask-user marker the loop names and re-run; the loop ends and the user sees the findings. Record the user's decision in `prd/review-exclusions.md`, and ask the user to run `~/.web-xp/bin/web-xp-approve-exclusions` in their own terminal. Never approve exclusions yourself; never record a deferral, an issue, or a decision that does not exist.
   - **Else if you can show it is wrong** — write a concrete reason to the review-responses file named in the loop's output: a quote from the standard, or a concrete case. Codex checks it next round.
   - **Else if you object to the proposed fix because of its cost** — first look for a cheaper fix that meets the rule, and apply it if there is one. If there is none, write the cost to the review-responses file as facts Codex can check: added files, network requests, bytes, or other code the fix changes. Codex checks the facts, then proposes a cheaper fix, drops the finding, or keeps it as a trade-off.
   - **Else** — fix it: send a new Write or Edit for that file. The hook applies it to the staged draft. A finding you can fix never goes to the user before the round limit.

   A reason that is not a quote from the standard, a concrete case, or a checkable cost does not count.
4. Re-run the loop. It ends when Codex returns no findings, when the ask-user marker is used for a user decision, or at the round limit: three counted rounds per change. A round counts only when a finding from the previous round comes back. A user message or a new turn does not reset the count. Every ending comes after a Codex run on the drafts as they are now. On every ending but no findings, the change is recorded as not reviewed clean, and the user sees each open finding labeled user decision, dispute Codex could not refute, trade-off, or not fixed by Claude.
5. When the loop ends, apply each draft: one Edit against the file on disk for an existing file, or one Write for a new file, whose result equals the draft. The user sees each call in the normal permission prompt, with any open findings.
6. Check your confidence:
   - **If you are confident the result meets the requirement** — present it.
   - **Else** (ambiguous requirement, contested finding, or a fix that may miss the intent) — stop and ask the user instead of presenting it as done.

Do not write app code with Bash; a hook reports a Bash command that changes it. At the end of a turn that wrote app code, the Stop hook reviews uncommitted changes the loop did not review.

## Before delivery or commit

1. Run `bash ~/.web-xp/bin/pre-commit-check.sh` — catches mechanical violations.
2. Review the diff against all applicable rules in `code-guidelines.md` from your Web XP install, including rules without automated checks.
3. Verify covered prose in the diff against the ER.

Correct violations introduced by the work before presenting it as complete. Required corrections are part of the authorized implementation.

## Claude Code

Use `/web-xp` to load the standards. Use `/web-xp-check` to audit the diff. Use `/web-xp-review` to review any code and, when explicitly asked or approved, apply fixes.

<!-- END WEB-XP -->
