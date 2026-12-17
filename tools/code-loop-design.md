# Review Workflow Loop — Design

This states the design of the Review Workflow Loop: what it is for, what it
reviews, the flow, where it is enforced, how disputes are settled, and when the
work may be presented. `code-loop.md` is the usage and reference doc.

## Purpose

Code the user's agent (Claude) writes gets an independent review from a second
agent (Codex) before Claude presents the result.

Three roles. Claude authors. Codex is the interim reviewer — it judges each
round, and Claude fixes the findings it accepts and re-runs until Codex is
clean. The user is the final reviewer — they arbitrate the findings that depend
on the use-case or product intent, and give final approval. Claude does not
present intermediate edits to the user for review; convergence runs
Claude-to-Codex, and the user sees the result.

What the loop is for:

- Catch Web XP standard violations in the change before the user sees it as
  done.
- Hold the change to Touched-Construct Ownership. When the change edits a
  construct — a function, a component, a selector block — that whole construct
  must conform to the standard, not only the lines that changed. The loop judges
  the touched construct, kept proportionate: the construct the change touched,
  not the untouched rest of the file.
- Settle a disputed or use-case-dependent finding with the user, rather than
  letting either agent decide it alone.

## What it reviews

The change is `git diff HEAD` — the working tree compared to the current commit,
staged and unstaged, plus untracked files that are not ignored, narrowed to app
code. For a branch, that is the diff on the branch's worktree HEAD. It is not a
diff against `main` or a merge-base.

App code is the files the standard governs: `.js`, `.mjs`, `.ts`, `.html`,
`.css`. Test code is out of scope — it gets a separate review approach, so the
loop does not judge it, and a turn that touches only test code does not trigger
it. A path is test code when it has a test directory anywhere in it (`test*/`,
`__tests__/`, `spec/`, `e2e/`) or its file name is `*.test.*` or `*.spec.*`. One
place — `review-scope.sh`, which `review-diff.sh`, the hook, and the loop all run
through — decides this, so they never disagree about what is in scope.

### The commit is the scope boundary

`git diff HEAD` is "what changed since the last commit." So committing is how
work leaves the review surface: once a task is finished, reviewed, and
presented, committing it advances `HEAD`, and the next task's review —
`git diff HEAD` again — sees only the next task's edits, measured against the
committed work as a fixed baseline.

This is the control for scope. The commit granularity is the review granularity.
Commit at task boundaries and each review is one task against a stable baseline.
Leave several tasks uncommitted in one tree and they are reviewed together.

It is also what keeps the loop from thrashing. A finished, committed task is not
in `git diff HEAD` anymore, so the reviewer cannot re-flag settled choices and
send the agent back to undo them. If a later task changes an earlier task's
committed code, that edit is reviewed as the later task's own change against the
committed baseline — the one line it changed, not the whole earlier task.

### Scope of judgment

A construct the change touches is judged as a whole against the standard —
Touched-Construct Ownership — not only on the lines that changed. The reviewer
is given the whole touched construct, not just the changed lines and a few lines
of context, so it can see where the function or selector block begins and ends
and judge it entire. Constructs the change did not touch, and the rest of the
file, stay out of scope.

Two bounds keep this from running away:

- **Ownership attaches to what the change reworks, not to a construct it only
  touches to update a reference.** A
  construct touched only by a mechanical reference update — a rename's call
  sites, an import path — is not audited as a whole; only the reference edit
  must be correct. This stops a fix from pulling new constructs into scope round
  after round.
- **Judge the whole construct, but fix only what is proportionate and local.** A
  gap a safe, local change closes — a rename, an extraction, a dead branch — is
  a blocking finding: fix it. A gap whose fix would propagate into other
  constructs, or needs a real refactor, is not fixed here: the agent reports it,
  writes it to the review-responses file so the loop stops raising it for the
  rest of this change, and — with the user — files it as a separate issue, or
  splits a whole propagating tier (an app-wide rename, a builder refactor) into
  its own commit or branch, so the current change stays focused and the work is
  not lost.

The reviewer's authority is conformance to the standard, not the choice of
approach. The loop does not revert the task's own change on the reviewer's
say-so. A clear standard violation is fixed to conform — the goal stays, the
method is brought into line. A finding that would undo or redesign the intended
change, and is a judgment call rather than a clear violation, is a use-case
decision: it goes to the user, is recorded once settled, and is not raised
again. Committing the settled change takes it out of scope for good.

### Untracked and scratch files

New app-code files the change adds are in scope: the review renders each
untracked, non-ignored app-code file as an addition, and the hook's gate and its
"same changes" check count them too. This is done without staging — the review
does not mutate the user's index. A scratch or ad hoc app-code file left in the
tree is therefore reviewed like anything else, which forces the choice the
standard already requires: make it a real test — which moves it into a test
directory and out of this loop's scope — or delete it. No dead code. Non-code
files and test code are not rendered, so they neither get judged nor change the
hash.

## Flow

1. Claude writes the code for the user's task with Write and Edit calls. A hook
   (`review-draft-hook.sh`) saves each call to an in-scope file as a draft in
   `.web-xp-drafts/staged/` and blocks it before the permission prompt, so the
   user sees no code Codex has not reviewed.
2. Claude runs `bash ~/.web-xp/tools/code-loop.sh --drafts`. It first runs
   `pre-commit-check` on the drafts. While that reports a problem, Codex does
   not run, and Claude fixes what it reports. Then Codex reviews all staged
   drafts in one run and returns findings as JSON.
3. Each finding states the fix Codex proposes. For each finding, Claude does
   one of:
   - fixes it, with a Write or Edit that updates the draft;
   - defers it, when fixing it properly would change more than the touched
     construct — propagate into other constructs, or need a larger refactor:
     does not force it into this change, records it in the review-responses file
     so the loop stops raising it, and files it as a separate issue, or splits a
     whole propagating tier into its own commit or branch;
   - disputes it with a concrete reason — a quote from the standard, or a
     concrete case — in the review-responses file; Codex checks it next round;
   - objects to the proposed fix because of its cost: first looks for a cheaper
     fix that meets the rule and applies it if there is one; otherwise states
     the cost as facts Codex can check (added files, network requests, bytes,
     or other code the fix changes). Codex checks the facts, then proposes a
     cheaper fix, drops the finding, or keeps it as a trade-off;
   - if Codex marked it as a user decision (its answer depends on the use-case
     or product intent) — stops and asks the user with the ask-user marker,
     once no open finding is one Claude can fix; the decision is recorded in
     `prd/review-exclusions.md`, and the user approves it with
     `web-xp-approve-exclusions`.

   A reason that is not a quote from the standard, a concrete case, or a
   checkable cost does not count.
4. Claude re-runs the loop. A finding reaches the user only as a user decision,
   a dispute Codex could not refute, a trade-off (Codex confirmed the cost
   facts, no cheaper fix meets the rule, and Codex keeps the finding), or a
   finding not fixed by Claude at the round limit. The loop ends when Codex
   returns no findings, when the ask-user marker is used for a user decision,
   or at the round limit: three counted rounds per change. A round counts only
   when a finding from the previous round comes back. A user message or a new
   turn does not reset the count. Every ending follows a Codex run on the code
   as it is then, so the findings the user sees come from a review of the code
   at handoff.
5. Claude applies the drafts: it repeats each Write or Edit, and the hook lets a
   call whose result equals a reviewed draft reach the user's permission
   prompt. When the loop ended with findings, the prompt comes with those
   findings, each labeled with its kind, and the change is recorded as not
   reviewed clean.
6. Presents only when Codex is clean and Claude is confident the work meets the
   requirement. Otherwise stops and asks the user.

### What "present" means

Present is Claude handing the finished, reviewed result back to the user at the
end of the turn. It is not commit and not deploy. The user decides what to do
with the result, including whether to commit it. Committing a presented task is
what settles it and sets the baseline for the next task's review.

The review happens before the user sees the code: in the permission prompt for
each Write or Edit, and at the end of the turn.

## Enforcement

Three hooks enforce the loop.

The staging hook (`review-draft-hook.sh`) runs before every Write, Edit,
MultiEdit and NotebookEdit call. It blocks each call to an in-scope file until
the loop has reviewed the result. It is registered with `onFailure: block`, so
a hook that fails or times out blocks the call.

The Bash check (`review-bash-hook.sh`) runs before and after each Bash command.
When a command changes uncommitted in-scope code, other than by moving,
renaming, or committing files, it tells Claude and the user
that Codex has not reviewed that code.

A Claude Code Stop hook (`review-stop-hook.sh`) enforces the loop at turn-end.
When Claude tries to end a turn in which it wrote code, and the code is
uncommitted — tracked or new — in a Web XP project, the hook runs Codex on the
uncommitted change, unless every changed file equals a draft the staged-drafts
loop reviewed. A turn that wrote no code, or only moved or renamed files, ends
with no review. If Codex has findings, it
blocks the stop and gives Claude the findings with Codex's proposed fixes. It
uses the same rules as the drafts loop for what reaches the user and for the
round limit.

The Stop hook allows the stop in three cases:

- a clean Codex review of the current changes;
- the ask-user marker, when an open finding is a user decision and no open
  finding is one Claude can fix;
- the round limit of three counted rounds on one change. A review that did not
  complete also counts, so a broken reviewer cannot trap the turn. The count is
  kept until the change is clean, committed or discarded; a new turn or a user
  message does not reset it.

When the stop is allowed with findings open, the user sees each one in Codex's
words, labeled user decision, dispute Codex could not refute, trade-off, or not
fixed by Claude. The hook runs Codex on the code as it is before every handoff,
so it never shows a finding from an earlier version.

The hooks stay silent outside a Web XP project, when `codex`/`jq` are missing,
or when `review-loop: off` is set in the project overlay.

## Discussion channels

Findings are not only fixed or silently dropped. The exchange with the reviewer,
and with the user, runs inside the loop:

- **Review-responses file** (`.web-xp-review-responses.md` at the worktree
  root): Claude's disputes and
  requests to explain a trigger. Fed to Codex the next round, so a dispute is
  answered in the loop, not through a side channel.
- **Exclusions ledger** (`prd/review-exclusions.md`): the user's settled
  out-of-scope decisions, with reasons. Fed to Codex every run, so a question
  the user has already closed is not re-raised. The agent can write the file, so
  only a version the user approved counts as decisions; unapproved changes go to
  Codex marked as not decisions, and `finish.sh` will not merge them.
- **Trigger field** (per finding): Codex fills in a concrete accidental-trigger
  scenario so the user can judge the risk.
- **Ask-user marker** (in the git directory): lets the turn end so Claude can
  ask the user, without the hook re-blocking.
- **The user's question to the agent**: on any finding, the user can ask the
  agent to explain it — how it is reached, why it matters here — and the agent
  answers from the code and the task before the user decides, not only when it
  defers.

## Dual exit

The loop ends one of two ways:

- Codex is clean **and** Claude is confident the work meets the requirement →
  present it.
- Codex is not clean, or Claude's confidence is not high enough (ambiguous
  requirement, contested finding, or a fix that may miss the intent) → stop and
  ask the user.

## What the design guarantees

- The user does not see a draft before the review loop for it has ended. A
  draft that did not come back clean is shown with its open findings.
- Nothing is presented without a Codex review of it. The hooks gate on the
  review, not on Claude's own judgment that the code is fine.
- No use-case question is settled by an agent alone. A finding whose answer
  depends on product intent goes to the user, with the accidental-trigger
  scenario described, and the decision is recorded.
