# `code-loop.sh` — Web XP cross-agent review

Runs an independent reviewer (Codex) over your **uncommitted change** — `git
diff HEAD` (tracked, staged and unstaged) plus any untracked app-code files, test
code excluded — against the Web XP standard, in two passes, and writes the
findings as JSON. The
script itself changes nothing in your code — no edit, stage, commit, or
checkout. It produces findings; you fix the ones you agree with and run it again.

The review is a loop: review → fix, dispute, or defer → re-run, until Codex is
clean or a finding needs the user to decide. A Claude Code Stop hook
(`review-stop-hook.sh`) can enforce the loop so it is not skipped — see
[Stop hook](#stop-hook). `code-loop-design.md` is the design spec behind the
tool (purpose, scope, flow, enforcement, discussion channels, the dual exit, and
what it guarantees).

## Prerequisites

On `PATH`: `git`, `jq`, and the `codex` CLI. The Web XP standard must be
installed at `~/.web-xp/code-guidelines.md`. `review-diff.sh` must sit beside
this script (it builds the change both the loop and the hook review).

### jq

The findings are JSON; the script uses `jq` to validate, filter, and merge them.
`jq` is a small single binary — install is seconds, not minutes.

```bash
# Homebrew, skipping the slow auto-update step:
HOMEBREW_NO_AUTO_UPDATE=1 brew install jq

# Or the standalone binary — no Homebrew, instant. Check your chip first with
# `uname -m`: arm64 = Apple Silicon, x86_64 = Intel (use amd64).
curl -L -o /usr/local/bin/jq \
  https://github.com/jqlang/jq/releases/download/jq-1.7.1/jq-macos-arm64 \
  && chmod +x /usr/local/bin/jq

jq --version   # confirm
```

### Codex CLI

Install and authenticate the `codex` CLI and confirm it is on `PATH`
(`command -v codex`). The script invokes it headless with
`--skip-git-repo-check -s workspace-write` so it can run outside a trusted
directory and write its findings file.

### Web XP standard

```bash
git clone https://github.com/GarrettS/web-xp.git ~/.web-xp && ~/.web-xp/bin/install.sh
# update later:
git -C ~/.web-xp pull && ~/.web-xp/bin/install.sh
```

Override the standard's path with the `WEB_XP_CG` environment variable if it
lives elsewhere.

## Usage

```bash
tools/code-loop.sh
```

```bash
cd <your-repo>
bash ~/.web-xp/tools/code-loop.sh
```

It reviews your uncommitted change — `git diff HEAD` (tracked, staged and
unstaged) plus untracked app-code files, test code excluded — relative to the
current commit. Any
arguments are ignored. It prints the findings and also writes them to
`REVIEW_LOOP_OUT` (default `./review-findings.json`).

## Pipeline

```
preconditions → build change (diff + new files) → general pass ─┐
                                                 → naming pass ──┴→ merge → write + print → exit
```

1. **Preconditions.** Verify `git`/`jq`/`codex` are present, the standard file
   and `review-diff.sh` exist, and `HEAD` resolves. Any failure exits `2`.
2. **Build the change.** `review-diff.sh` assembles what both passes read:
   `git diff HEAD` plus each untracked, non-ignored app-code file rendered as an
   addition (names are listed NUL-delimited, so unicode and odd names are
   included exactly). Scope — app code, with test code excluded — is decided in
   one place, `review-scope.sh`, which the builder, the hook, and the loop all run
   through, so they never disagree. It is hashed from its raw bytes
   (`git hash-object --no-filters --stdin`), and the hash, round number, and
   finding count are recorded in the git directory (see [State](#state)) so the
   Stop hook can tell whether the current change has a clean review. The hook
   builds and hashes the change with the same script, so the two never disagree
   on what "the same change" is. A git error while building exits `2` rather
   than review a partial change.
3. **General pass.** `codex` reads the standard, reads each touched file in
   full, and reviews the change — judging each construct the change touches (a
   function, a component, a selector block) as a whole against the standard, not
   only the changed lines (Touched-Construct Ownership). It leaves untouched
   constructs and the rest of a file alone. It is also given the maintainer's
   exclusions ledger and Claude's responses from the last round (see
   [Discussion](#discussion)). It writes a JSON array of findings; a reviewer
   that fails or returns invalid output exits `3` and hands back rather than
   record a false "clean".
4. **Naming pass** (detect → judge):
   - *Detect (deterministic):* a text extractor pulls every class name the change
     **adds** — CSS selectors (`.name`), and the strings in `class="…"`,
     `className …="…"`, and `classList.add/remove/toggle("…")` — de-duplicated.
   - *Judge (focused):* that list, and nothing else, goes to a `codex` pass
     whose only job is naming. It returns `{name, verdict, reason}` per name;
     the `flag` verdicts become findings. A reviewer failure here also exits `3`.
5. **Merge.** General findings + naming findings are concatenated and written to
   the output file.
6. **Report.** Print the round number, a line per finding (with its accidental-
   trigger scenario when present), and the next-step options; or `clean` if
   empty. Exit `0`. Nothing is edited.

## Discussion

Findings are not only fixed or silently ignored. The loop carries the exchange
with the reviewer, so a dispute, a deferral, or an out-of-scope decision is
resolved in one place instead of a side channel:

- **Dispute, or ask how a finding is triggered.** Write your reasoning to the
  review-responses file (`<git-dir>/.web-xp-review-responses.md`) and re-run. The
  next round feeds it to Codex, which either withdraws the finding or — if you
  asked how it is reached — fills in the finding's `trigger` field with a
  concrete accidental scenario so you can judge it.
- **Refactor, or prove the scope is larger.** When Codex flags a touched
  construct, Claude refactors it in this change, or proves to Codex that the
  refactor would propagate changes outside the scope of this task. A touched
  construct with no dependencies outside this task — no code outside the change
  that the fix would have to change — is brought into conformance in this change.
  Filing a bug never removes the duty to refactor now. A deferral goes through
  these steps, in order, each written in the review-responses file, and each
  waits for Codex's approval before the next:
  1. **Prove scope creep, and nothing else.** List the dependencies outside this
     task, with file and line, that the fix would have to change. Codex checks
     each one in the working tree. With none, the construct is fixed in this
     change. A refactoring or draft given before this step is approved is
     rejected. On approval, the script records the deferral with an id (`D1`,
     `D2`, ...) in the state directory, where Claude cannot create one.
  2. **Propose the refactoring and draft the issue,** under the id. The
     refactoring is what this change can do: the shared base extracted into the
     module or file that owns it, applied to the constructs in this change, so
     the outside dependencies can move onto it. The draft names the construct,
     lists the outside dependencies to migrate, and describes the refactoring.
  3. **Get approval for both.**
  4. **Apply the local fix and refactor.** Report it under the id, with no
     issue.
  5. **Get approval for the applied fix.**
  6. **Redraft the issue if the fix changed anything,** until Codex approves the
     draft. The script records the approved fix and final draft.
  7. **File the issue, including the patch and details.** Give the id, the
     issue's link, and its text.

  Every deferral goes through the **deferral pass**, a separate Codex run over
  Claude's responses and any unapproved ledger changes. It has network access so
  Codex can open the issue's link; the other runs stay offline. The script
  decides each deferral's step from its own record, not from Claude's text, and
  enforces the order: a draft before step 1 is approved, an issue filed before
  step 6, an id not on record, a link Codex cannot open, or an issue that does
  not match the approved draft or lacks the patch and details fails the
  deferral. Every deferral short of a proven issue stays a finding, so the loop
  cannot come back clean in between. A missing or invalid verdict hands the
  review back.

  A deferral keeps its id across rounds. A deferral restated without its id is
  matched to the record for the same construct in the same file — names with
  the same words match, ignoring case, punctuation and word order — and judged
  at that record's next step. It never gets a second id. The deferral pass
  prints each deferral with its id and step, so a deferral that repeats a step
  is visible.
- **Settled decisions.** A finding whose answer depends on the use-case or
  product intent is for the user to decide, not either agent. Record the decision
  and its reason in `prd/review-exclusions.md`, then ask the user to run
  `~/.web-xp/bin/web-xp-approve-exclusions` in their own terminal. It shows what
  changed since the last approval and asks. The loop feeds the ledger to Codex on
  every run, so a closed question is not re-raised, but only an approved version
  counts as decisions: changes made since the last approval go to Codex marked
  as not decisions, and `finish.sh` will not merge a ledger change the user has
  not approved. The agent can write the ledger; without the approval, one false
  entry would switch off review of the code it names. (Only the general pass
  reads the ledger today; see [Limitations](#limitations).)
- **Stop to ask the user.** When a finding needs the user, create
  `<git-dir>/.web-xp-review-ask-user`. The Stop hook then lets the turn end so
  Claude can ask, instead of blocking until Codex is clean.

## State

The loop and the hook record these in the git directory (inside `.git/`, never
committed):

- `.web-xp-review-round` — the round number.
- `.web-xp-review-hash` — the raw-byte hash of the change Codex last reviewed.
- `.web-xp-review-findings` — the finding count from that review.
- `.web-xp-review-blocks` — the Stop hook's block counter (its escape cap).
- `.web-xp-review-responses.md` — your responses to findings (you write this).
- `.web-xp-review-ask-user` — the marker that lets the turn end to ask the user.
- `.web-xp-codex-last.log` — Codex's streamed reasoning, kept off-screen;
  consulted only when a pass returns invalid output.

Ledger approvals are kept outside the worktree, in the state directory
(`${WEB_XP_STATE_DIR:-~/.web-xp/state}`), keyed by the repo's main worktree path
so every worktree of a repo shares them:

- `<repo-key>.review-exclusions.approved/<hash>.md` — one copy of each approved
  ledger version, named by its git blob hash.
- `<repo-key>.review-exclusions.log` — one line per approval: time, hash,
  worktree.
- `<worktree-key>.deferral-approvals.json` — the deferrals Codex approved
  in that worktree, with each approved step: the scope (id, file, construct, the
  outside dependencies), the refactoring and issue draft, and the applied fix
  and final draft, each with its time. Written only by the deferral pass.
  `worktree-key` is the worktree's path with `/` replaced by `%`.

## Stop hook

`review-stop-hook.sh` is a Claude Code Stop hook. It runs no review itself — it
is a gate. When Claude tries to finish a turn with uncommitted code changes
(tracked or new) in a Web XP project, it checks the state above; if the current
change does not have a clean Codex review, it blocks the stop and tells Claude to
run this loop and summarize the result. Claude leaves the loop by a clean review,
by stopping to ask the user (the ask-user marker), or by a block cap after a few
rounds (by which point the round-3 escalation has told Claude to ask the user).
On any error it cannot resolve — missing tools, an unbuildable change, state it
cannot persist — it stays silent and allows the stop rather than trap the turn.
Register it in `~/.claude/settings.json`:

```json
"hooks": { "Stop": [ { "hooks": [ { "type": "command", "command": "bash ~/.web-xp/tools/review-stop-hook.sh" } ] } ] }
```

It stays silent (allows the stop) outside a Web XP project, when `codex`/`jq`
are missing, or when `review-loop: off` is set in the project overlay.

### Session root

The hook gates only the directory the session is launched in — the `cwd` it is
handed. Launch each editing session rooted in the checkout or worktree it edits.
Do not create a worktree mid-session and keep working from a session rooted
elsewhere: the edits move to the worktree, but the hook keeps watching the launch
root, finds it clean, and allows the stop with no review. Needing isolation
mid-task means relaunching rooted in the worktree, not `cd`-ing into one. A
session rooted in a worktree also gets its own loop state — `git rev-parse
--git-dir` returns that worktree's git dir — so it never collides with the
primary checkout or another agent.

## Output

A JSON array of findings. Each:

```json
{ "file": "string", "line": 0, "rule": "string", "problem": "string", "fix": "string", "trigger": "string" }
```

`trigger` describes how the problem is reached, especially by accident, when the
finding's seriousness depends on that; it is `""` for a clear-cut rule violation.
Naming findings carry `file: ""`, `line: 0` — the class name is in `problem`; the
fixer locates references by name.

## Exit codes

- `0` — completed (clean, or findings written).
- `2` — missing prerequisite, missing standard, unresolved ref, or a git error
  while building the change.
- `3` — a reviewer failed or returned invalid output; the run hands back rather
  than record a false "clean".

## Design

- **The script has no side effects** — no checkout, no commit — so it can be
  re-run freely. Iteration is `review → fix, dispute, or defer → re-run`; the
  Stop hook, not the script, drives it.
- **Scoped to the change, judged by construct.** The change is `git diff HEAD`
  plus untracked new files, narrowed to app code (test code is excluded and gets a
  separate review approach); committing settled work is what removes it from scope
  (the commit is the scope boundary). Within the change, a touched construct is
  judged as a whole (Touched-Construct Ownership), not only its changed lines,
  while untouched constructs and the rest of a file stay out of scope.
- **The change is built once, in `review-diff.sh`.** The loop and the Stop hook
  both run it and hash the raw bytes the same way, so they never disagree on what
  "the same change" is.
- **A failed review is never a clean review.** Outputs are not pre-filled with a
  clean value; a reviewer that fails or returns nothing hands back (`3`).
- **Two passes, because naming is a *systematic* blind spot.** The free-form
  general pass reliably drops class-name violations when heavier findings compete
  for attention (observed on a real diff: `.inp`, `.muted`, `.inline-value` sat
  in the added lines and went unflagged). The dedicated enumerate-then-judge
  naming pass guarantees the sweep.

## Limitations

- **Not a completion gate on its own.** A clean result is not proof of
  conformance.
- **The general pass is stochastic** — different runs surface different findings.
  For higher recall, run it several times and union; the naming pass is
  near-deterministic and needs no resampling.
- **The naming extractor is text, not a parser** — it over-extracts at the
  margins (harmless; the judge filters) and does not see class names built by
  string concatenation.
- **Ledger approval is a barrier, not proof.** On one machine an agent running
  as the user with full shell access can write anything the user can.
  `install.sh` adds rules to `~/.claude/settings.json` that block the direct
  routes in every permission mode, including auto mode: a deny rule for edits
  under `~/.web-xp/state` and for running `web-xp-approve-exclusions`, and an
  auto-mode soft-deny entry so the classifier blocks indirect writes (`cp`, `mv`,
  a script). The approval command's terminal check only stops an accidental run;
  `script` can fake a terminal. A forged approval still leaves a log line and a
  transcript record. The rules name the default state directory; if you set
  `WEB_XP_STATE_DIR`, add matching rules for it.
- **Only the general pass reads the exclusions ledger.** A class-name decision
  cannot yet be excluded; the naming pass still flags it.
- **The deferral pass has network access.** Codex needs it to open the link
  Claude gives as proof of a filed issue. An issue behind a login Codex does not
  have cannot be opened, so a deferral citing it is rejected; Claude must give a
  link Codex can open.
- **The reviewer runs with `-s workspace-write`** so it can write its findings
  file, which also lets it modify the checkout; a read-only sandbox with
  output captured through the CLI is tracked as separate hardening. The sandbox
  flags (`--skip-git-repo-check -s workspace-write`) are install-dependent and
  marked `VERIFY` in the source.
- **The Stop hook is global.** `install.sh` registers it in
  `~/.claude/settings.json` (idempotent, backing the file up first; it prints a
  manual step instead when `jq` is absent), and `uninstall.sh` removes it. It
  fires in every project but no-ops outside a Web XP project and when
  `codex`/`jq` are missing, so it never runs a review where it should not.
