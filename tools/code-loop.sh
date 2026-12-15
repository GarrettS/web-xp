#!/usr/bin/env bash
#
# code-loop.sh — the cross-agent review, run without a human relay.
#
# Codex reviews your uncommitted change — `git diff HEAD` (tracked, staged and
# unstaged) plus any untracked new code files — against the Web XP standard and
# returns findings as JSON. Two passes run each time:
#   - a GENERAL pass over the whole change against the whole standard, judging
#     each touched construct as a whole (Touched-Construct Ownership);
#   - a NAMING pass that pulls every class name the change adds out of the text,
#     then judges only those names, so a class-name sweep happens even when
#     heavier architectural findings would otherwise crowd it out.
# The two results are merged, printed, and written to a file.
#
# A reviewer that fails or returns nothing hands the review back (exit 3); it is
# never recorded as a clean result.
#
# It is REVIEW ONLY. It does not edit, stage, commit, or check out anything. It
# produces the findings and hands them back — fixing is done interactively, with
# Claude reading the code and the person in the loop, because naming the right
# domain concept takes judgment the review cannot make for you.
#
# (The name is historical: the "loop" was the manual relay between the two
#  agents. This script removes that relay; it no longer iterates.)
#
# Usage:
#   tools/code-loop.sh [worktree]
#   tools/code-loop.sh --drafts [worktree]
#
# Reviews your uncommitted change — `git diff HEAD` plus untracked new code
# files — relative to the current commit. An optional argument names the
# worktree to review; it defaults to the current directory.
#
# With --drafts it reviews the drafts the staging hook (review-draft-hook.sh)
# saved, together with the uncommitted change, before the user sees them. See
# the section "staged drafts" below.
#
# Output: prints the findings, and writes them as a JSON array to
# $REVIEW_LOOP_OUT (default ./review-findings.json) for Claude to read. Codex's
# own reasoning streams to the screen as it reviews, so each round is visible;
# set REVIEW_LOOP_VERBOSE=0 to hide it (it still goes to the per-worktree log).
# With --drafts it is hidden unless REVIEW_LOOP_VERBOSE=1.
#
# Needs on PATH: git, jq, the `codex` CLI.
# Needs the standard installed at ~/.web-xp/code-guidelines.md (run install.sh).
#
# The codex invocation depends on how codex behaves in your install; it is
# marked VERIFY below.
#
set -euo pipefail
shopt -s nocasematch

# Sibling scripts, located by this script's own directory so they work however
# the script is invoked: the shared change-set builder (review-diff.sh) and the
# shared scope filter (review-scope.sh). The Stop hook uses the same two, so they
# agree on the change, its hash, and which files are in scope.
script_dir="$(cd "${0%/*}" 2>/dev/null && pwd)"
diff_builder="${script_dir}/review-diff.sh"
scope_filter="${script_dir}/review-scope.sh"
# The approval check for the review-exclusions ledger, shared with finish.sh.
exclusions_lib="${script_dir}/review-exclusions.sh"

# The paths of staged drafts and their review state, shared with the staging
# hook and the Stop hook.
drafts_lib="${script_dir}/review-drafts.sh"
# The rules for which findings reach the user, and the round limit, shared with
# the Stop hook.
findings_lib="${script_dir}/review-findings.sh"
# The greppable check that runs on the drafts before Codex. It is in bin/, next
# to tools/, both in this repo and in an install (~/.web-xp/bin/).
pre_commit_check="${script_dir}/../bin/pre-commit-check.sh"

# Arguments: --drafts reviews the staged drafts; any other argument is the
# worktree to review. The default worktree is the current directory.
# Everything below runs relative to it, so the review targets this worktree and
# its branch, not wherever the script was launched from. The sibling scripts
# above are located by this script's own path, so this cd does not affect them.
drafts_mode=0
wt=""
for arg in "$@"; do
  case "$arg" in
    --drafts) drafts_mode=1 ;;
    *) wt="$arg" ;;
  esac
done
if [ -n "$wt" ]; then
  git -C "$wt" rev-parse --is-inside-work-tree >/dev/null 2>&1 \
    || { echo "not a git worktree: $wt"; exit 2; }
  cd "$wt" || { echo "cannot enter worktree: $wt"; exit 2; }
fi

standard="${WEB_XP_CG:-$HOME/.web-xp/code-guidelines.md}"
out="${REVIEW_LOOP_OUT:-review-findings.json}"

# Temp files: the general pass output, the raw naming verdicts, the naming
# findings derived from them, the change both passes read, and the touched-file
# list. The merged result is written to $out and kept.
general="$(mktemp)"
naming_raw="$(mktemp)"
naming_findings="$(mktemp)"
diff_file="$(mktemp)"
touched_tmp="$(mktemp)"
deferral_raw="$(mktemp)"
deferral_findings="$(mktemp)"
trap 'rm -f "$general" "$naming_raw" "$naming_findings" "$diff_file" "$touched_tmp" "$deferral_raw" "$deferral_findings"' EXIT

# Fail early and plainly if a prerequisite is missing. No `claude` — this script
# does not fix anything.
for tool in git jq codex; do
  command -v "$tool" >/dev/null || { echo "missing required tool: $tool"; exit 2; }
done
[ -f "$standard" ] || { echo "standard not found: $standard (run install.sh)"; exit 2; }
[ -f "$diff_builder" ] || { echo "missing change-set builder: $diff_builder (reinstall)"; exit 2; }
[ -f "$exclusions_lib" ] || { echo "missing exclusions check: $exclusions_lib (reinstall)"; exit 2; }
[ -f "$drafts_lib" ] || { echo "missing drafts paths: $drafts_lib (reinstall)"; exit 2; }
[ -f "$findings_lib" ] || { echo "missing findings rules: $findings_lib (reinstall)"; exit 2; }
if [ "$drafts_mode" -eq 1 ] && [ ! -f "$pre_commit_check" ]; then
  echo "missing pre-commit-check: $pre_commit_check (reinstall)"
  exit 2
fi
# shellcheck source=review-exclusions.sh
. "$exclusions_lib"
# shellcheck source=review-drafts.sh
. "$drafts_lib"
# shellcheck source=review-findings.sh
. "$findings_lib"
git rev-parse --verify HEAD >/dev/null 2>&1 || { echo "no commit to diff against (HEAD is unborn)"; exit 2; }

# A usable result is a JSON array whose every element carries the five fields
# with the right types. Length alone does not prove that, and an empty or
# truncated file must not pass as "clean".
valid_findings() {
  jq -e 'type == "array" and all(.[];
    (.file | type == "string") and (.line | type == "number") and
    (.rule | type == "string") and (.problem | type == "string") and
    (.fix | type == "string"))' "$1" >/dev/null 2>&1
}

# Detect step of the naming pass: pull candidate class names out of the ADDED
# lines of the change. Two sources: CSS selector lines that begin with a class
# (".name"), and the class strings in class="...", className ...="...", and
# classList.add/remove/toggle("..."). Multi-class strings are split into words,
# results are filtered to valid class tokens and de-duplicated. It is text, not
# a parser, so it over-extracts at the margins — harmless, since the judge keeps
# non-issues. It does not see class names built by string concatenation.
extract_class_names() {
  {
    # CSS selectors: added lines whose first non-space character is a class dot.
    # Skip JS lines that also lead with a dot but are not selectors: a spread
    # (...x) and method-chain continuations (.foo(...)). A class selector is
    # never immediately followed by "(", so method calls are dropped first.
    grep -E '^\+[[:space:]]*\.' "$1" \
      | grep -vE '^\+[[:space:]]*\.\.\.' \
      | sed -E 's/\.[A-Za-z][-_A-Za-z0-9]*\(/ /g' \
      | grep -oE '\.[A-Za-z][-_A-Za-z0-9]*' | tr -d '.'
    # Class strings in HTML/JS, anchored on the keyword so other quoted text on
    # the line (textContent, placeholders) is not captured. Handles both quote
    # styles.
    grep '^+' "$1" \
      | grep -oE "class=[\"'][^\"']*[\"']|className[[:space:]:=]+[\"'][^\"']*[\"']|classList\.[a-z]+\([^)]*\)" \
      | grep -oE "[\"'][^\"']*[\"']" | tr -d "\"'" | tr ' ' '\n'
  } | grep -E '^[A-Za-z][-_A-Za-z0-9]*$' | sort -u
}

# Judge step: hand the enumerated names to a reviewer whose only job is naming,
# then turn each flagged name into a review finding. A reviewer failure or
# invalid output hands the whole review back rather than quietly dropping the
# naming sweep.
run_naming_pass() {
  echo "[]" > "$naming_findings"
  local names
  names="$(extract_class_names "$diff_file")" || true
  [ -n "$names" ] || { echo "  naming pass: no class names added"; return 0; }
  echo "  naming pass: judging $(printf '%s\n' "$names" | grep -c .) class name(s)"
  : > "$naming_raw"
  local naming_rc=0
  # VERIFY: --skip-git-repo-check -s workspace-write let codex write the file in
  # testing; confirm on your install that it emits only JSON into that file.
  # Codex streams its whole reasoning to stdout; this script reads only the JSON
  # file Codex writes. show_codex puts the stream in the log and on the screen.
  [ "$verbose" = "1" ] && echo "  ── Codex · naming pass ──"
  codex exec --skip-git-repo-check -s workspace-write "Read ${standard}. Below are class names added in one diff, one per \
line. Judge EACH name on its own against that standard's rule on semantic class \
and id selectors: flag names that describe appearance, a layout box, a visual \
rank, the widget the element already is, or that abbreviate the element type; a \
name must carry the domain concept; state and modifier names such as editing, \
invalid, or busy are acceptable. Write ONLY a JSON array to ${naming_raw}; each \
element {\"name\":\"\",\"verdict\":\"flag\" or \"keep\",\"reason\":\"\"}. Put \
nothing else in that file. Names:
${names}" < /dev/null 2>&1 | show_codex || naming_rc=$?
  if [ "$naming_rc" -ne 0 ]; then
    echo "  naming pass: reviewer did not complete (exit ${naming_rc}) — handing back to you (see ${codex_log})"
    exit 3
  fi
  jq '[.[] | select(.verdict == "flag") | {
        file: "", line: 0,
        rule: "CSS — Semantic class and id selectors",
        problem: ("class `" + .name + "` is generic, presentational, or restates the element type: " + .reason),
        fix: ("Name the domain concept that `" + .name + "` represents and update every reference, or drop the class and style the element or attribute.")
      }]' "$naming_raw" > "$naming_findings" 2>/dev/null \
    || { echo "  naming pass: judge did not return valid JSON — handing back to you (see ${codex_log})"; exit 3; }
  echo "  naming pass: $(jq 'length' "$naming_findings" 2>/dev/null || echo 0) name(s) flagged"
}

# Deferral pass. Every place Claude leaves a finding unfixed for later — in its
# responses, or in unapproved changes to the exclusions ledger — goes to a
# reviewer that judges it against Touched-Construct Ownership. A deferral goes
# through these steps, in order, each written in the review-responses file, and
# each waits for the reviewer's approval before the next:
#
#   1. Prove scope creep, and nothing else: list the dependencies outside this
#      task, with file and line, that the fix would have to change. On approval
#      the script records the deferral with an id in the state dir, outside the
#      worktree, so Claude cannot create one.
#   2. Under the id, propose the refactoring that can be done in this change
#      (the shared base extracted into the module or file that owns it, applied
#      to the constructs in this change) and draft the issue for the rest.
#   3. Approval of the refactoring and the draft; the script records both.
#   4. Apply the local fix and refactor; report it under the id, with no issue.
#   5. Approval of the applied fix.
#   6. If the fix changed anything, redraft the issue until it is approved. The
#      script records the approved fix and final draft.
#   7. File the issue, including the patch and details, and prove it: give the
#      id, the issue's link, and its text. The reviewer opens the link and checks
#      it against the approved draft and the patch.
#
# The script decides the step from its own record, not from Claude's text. A
# draft before the scope is approved, an issue filed before the fix and draft
# are approved, an id the script did not record, a link the reviewer cannot
# open, or an issue that does not match fails the deferral. Every deferral that
# is not complete is a finding, so the loop cannot come back clean until the
# issue is filed and proven. This pass runs Codex with network access so it can
# open the link; the other passes stay offline.
run_deferral_pass() {
  echo "[]" > "$deferral_findings"
  local claims=""
  [ -f "$resp_file" ] && claims="${claims}Claude's responses to your findings:
$(cat "$resp_file")
"
  [ "$ledger_unapproved" -eq 1 ] && claims="${claims}
Changes to the exclusions ledger that the maintainer has not approved:
$(exclusions_diff .)
"
  [ -n "$claims" ] || { echo "  deferral pass: no responses or unapproved ledger changes"; return 0; }

  # Deferrals recorded by earlier rounds of this worktree.
  local top approvals_file approvals
  top="$(git rev-parse --show-toplevel)"
  approvals_file="$(exclusions_state_dir)/$(printf '%s' "$top" | tr '/' '%').deferral-approvals.json"
  approvals="[]"
  [ -f "$approvals_file" ] && approvals="$(cat "$approvals_file")"
  jq -e 'type == "array"' <<< "$approvals" >/dev/null 2>&1 || approvals="[]"

  : > "$deferral_raw"
  local deferral_rc=0
  [ "$verbose" = "1" ] && echo "  ── Codex · deferral pass ──"
  codex exec --skip-git-repo-check -s workspace-write -c sandbox_workspace_write.network_access=true "Read the section Touched-Construct Ownership in ${standard}. Below are Claude's statements about findings it has not fixed. Find every deferral in them: each place Claude leaves a finding or a nonconforming construct unfixed and says it is, or will be, handled later or elsewhere — deferred, pre-existing, out of scope, filed, a follow-up, a separate issue, or a request to defer. Read the construct and the change in the working tree.
${drafts_note}
A deferral goes through these steps, in order, and each waits for your approval before the next: (1) Claude proves scope creep, and nothing else; (2) Claude proposes the refactoring that can be done in this change and drafts the issue for the rest; (3) you approve both; (4) Claude applies the local fix and refactor; (5) you approve the applied fix; (6) if the fix changed anything, Claude redrafts the issue until you approve it; (7) Claude files the issue, including the patch and details, and proves it. Filing a bug never removes the duty to refactor now.

For each deferral, set approval_id to the id of the deferral on record below for the same construct in the same file, whether or not Claude cites that id. Leave approval_id empty only when no deferral on record covers that construct. Never treat a construct already on record as a new deferral. The record shows which steps are approved: scope_approved, proposal_approved, fix_confirmed. Judge the deferral at its next step:

No id — step 1, scope:
- outside_deps: does the construct have dependencies outside this task — code outside this change that the fix would have to change? Check every dependency Claude lists, and any you find, in the working tree. List the real ones (file and line) in outside_deps_found. With none, there is no scope creep: the construct is brought into conformance in this change. Push back: say what to fix here.
- draft_given: did Claude already propose a refactoring or draft an issue? That comes only after you approve the scope.
- If Claude has already filed an issue, the deferral is invalid.

An id with proposal_approved not true — steps 2 and 3, proposal:
- refactor_ok: does Claude propose a refactoring for this change — the shared base extracted into the module or file that owns it, applied to the constructs in this change — so the outside dependencies can move onto it? Summarize it in refactor.
- draft_ok: does Claude give an issue draft that names the construct, lists the outside dependencies to migrate, and describes the refactoring they will move onto? Copy the draft into draft.

An id with proposal_approved true and fix_confirmed not true — steps 4 to 6, fix:
- fix_ok: is the approved refactoring applied in this change, done properly, so the outside dependencies can move onto it? Summarize what was applied, and where, in refactor.
- draft_ok: does the current issue draft match the applied fix? If the fix differs from the approved refactoring, Claude must give a redrafted issue; judge the redraft. Copy the draft you judged into draft.

An id with fix_confirmed true — step 7, issue:
- issue_opened and issue_ok: open the link Claude gives yourself; you have network access for this. Set issue_opened true only if you opened the link and read the issue there. Set issue_ok true only if the issue matches the approved draft on record, includes the patch of the local fix and the details, names the construct, and lists the outside dependencies to migrate. Never take Claude's text as proof on its own.

Set issue to the link of any issue Claude says it filed, at any step. Set verdict to accept only when every check for the step holds.

Write ONLY a JSON array to ${deferral_raw}, one element per deferral: {\"file\":\"\",\"line\":0,\"construct\":\"\",\"claim\":\"Claude's words\",\"approval_id\":\"\",\"outside_deps\":false,\"outside_deps_found\":\"\",\"draft_given\":false,\"refactor\":\"\",\"refactor_ok\":false,\"fix_ok\":false,\"draft\":\"\",\"draft_ok\":false,\"issue\":\"the link Claude gave, or empty\",\"issue_opened\":false,\"issue_ok\":false,\"verdict\":\"accept\" or \"reject\",\"reason\":\"\"}. Use false for checks that do not apply to the step. Use [] only when there is no deferral. Put nothing else in that file.

Deferrals on record (recorded by the review script; Claude cannot add to them):
${approvals}

${claims}" < /dev/null 2>&1 | show_codex || deferral_rc=$?
  if [ "$deferral_rc" -ne 0 ]; then
    echo "  deferral pass: reviewer did not complete (exit ${deferral_rc}) — handing back to you (see ${codex_log})"
    exit 3
  fi
  jq -e 'type == "array" and all(.[];
      (.file | type == "string") and (.line | type == "number") and
      (.construct | type == "string") and (.claim | type == "string") and
      (.approval_id | type == "string") and
      (.outside_deps | type == "boolean") and (.outside_deps_found | type == "string") and
      (.draft_given | type == "boolean") and
      (.refactor | type == "string") and (.refactor_ok | type == "boolean") and (.fix_ok | type == "boolean") and
      (.draft | type == "string") and (.draft_ok | type == "boolean") and
      (.issue | type == "string") and (.issue_opened | type == "boolean") and (.issue_ok | type == "boolean") and
      (.verdict | type == "string") and (.reason | type == "string"))' "$deferral_raw" >/dev/null 2>&1 \
    || { echo "  deferral pass: reviewer did not return valid verdicts — handing back to you (see ${codex_log})"; exit 3; }

  # Two names refer to the same construct when they have the same words,
  # ignoring case, punctuation and word order: "photo-component selectors" and
  # "Selectors, photo component" match. construct_key turns a name into that
  # word list. The jq definition is shared by the steps below.
  local key_def='def construct_key: ascii_downcase | gsub("[^a-z0-9]+"; " ") | split(" ") | map(select(length > 0)) | unique;'

  # Give an uncited deferral the id of the record that already covers it. Codex
  # is told to do this, but when it leaves approval_id empty, look for a record
  # in the same file with the same construct words and use the first one. Without
  # this, a restated deferral is judged at step 1 again and gets a new id every
  # round, so the loop never comes back clean.
  local matched
  matched="$(jq --argjson ap "$approvals" "${key_def}"'
      map(. as $d
        | if $d.approval_id != "" then .
          else ($ap | map(select(.file == $d.file and (.construct | construct_key) == ($d.construct | construct_key))) | first) as $r
            | if $r == null then . else . + {approval_id: $r.id} end
          end)' "$deferral_raw")" \
    || { echo "  deferral pass: could not read the verdicts — handing back to you (see ${codex_log})"; exit 3; }

  # Tag each verdict with its step, taken from the script's own record: scope
  # (no id), proposal, fix, issue, or unknown (an id not on record).
  local judged
  judged="$(jq --argjson ap "$approvals" '
      map(. as $d | ($ap | map(select(.id == $d.approval_id)) | first) as $r
        | . + {step: (if $d.approval_id == "" then "scope"
                      elif $r == null then "unknown"
                      elif ($r.proposal_approved != true) then "proposal"
                      elif ($r.fix_confirmed != true) then "fix"
                      else "issue" end)})' <<< "$matched")" \
    || { echo "  deferral pass: could not read the verdicts — handing back to you (see ${codex_log})"; exit 3; }

  # Record what the reviewer approved this round: a scope (new id), a proposal,
  # or a fix with its final draft. Ids continue from the existing record. Two
  # accepted step-1 deferrals for the same file and construct get one id.
  local now updated
  now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  updated="$(jq -n --argjson ap "$approvals" --argjson j "$judged" --arg t "$now" "${key_def}"'
      ($j | map(select(.step == "scope" and .issue == "" and (.draft_given | not) and .outside_deps and .verdict == "accept"))
          | unique_by([.file, (.construct | construct_key)])
          | to_entries
          | map({id: ("D" + ((.key + ($ap | length) + 1) | tostring)), file: .value.file,
                 construct: .value.construct, outside_deps: .value.outside_deps_found,
                 scope_approved: true, time: $t})) as $new
      | ($j | map(select(.step == "proposal" and .issue == "" and .refactor_ok and .draft_ok and .verdict == "accept"))) as $props
      | ($j | map(select(.step == "fix" and .issue == "" and .fix_ok and .draft_ok and .verdict == "accept"))) as $fixes
      | ($ap + $new) | map(. as $r
          | ($props | map(select(.approval_id == $r.id)) | first) as $p
          | ($fixes | map(select(.approval_id == $r.id)) | first) as $f
          | if $p then . + {proposal_approved: true, refactor: $p.refactor, draft: $p.draft, proposal_time: $t}
            elif $f then . + {fix_confirmed: true, fix: $f.refactor, draft: $f.draft, fix_time: $t}
            else . end)')" \
    || { echo "  deferral pass: could not read the verdicts — handing back to you (see ${codex_log})"; exit 3; }
  if [ "$(jq -c . <<< "$updated")" != "$(jq -c . <<< "$approvals")" ]; then
    mkdir -p "$(dirname "$approvals_file")" \
      && printf '%s\n' "$updated" > "${approvals_file}.tmp" \
      && mv "${approvals_file}.tmp" "$approvals_file" \
      || { echo "  deferral pass: could not record approvals in ${approvals_file} — handing back to you"; exit 3; }
  fi

  # Every deferral that is not complete becomes a finding.
  jq --argjson ap "$approvals" --argjson up "$updated" "${key_def}"'
      def finding($problem; $fix): {file, line, rule: "Touched-Construct Ownership — deferral", problem: $problem, fix: $fix, trigger: ""};
      def name: "`" + .construct + "`";
      [.[] | . as $d |
        if .step == "scope" then
          if .issue != "" then
            finding("Deferral of " + name + " rejected: an issue was filed before the scope was approved. " + .reason;
                    "Prove scope creep, and nothing else: list the dependencies outside this task, with file and line, that the fix would have to change.")
          elif (.outside_deps | not) then
            finding("Deferral of " + name + " rejected: it has no dependencies outside this task, so there is no scope creep; it is brought into conformance in this change. " + .reason;
                    "Fix " + name + " in this change, and withdraw the deferral.")
          elif .draft_given then
            finding("Deferral of " + name + " rejected: a refactoring or issue draft was given before the scope was approved. " + .reason;
                    "Submit the scope proof alone: the dependencies outside this task, with file and line. Propose the refactoring and draft the issue only after it is approved.")
          elif .verdict != "accept" then
            finding("Scope for " + name + " not approved: " + .reason; "Address the reason, or fix it in this change.")
          else
            ($up | map(. as $u | select($u.file == $d.file and ($u.construct | construct_key) == ($d.construct | construct_key) and (([$ap[].id] | index($u.id)) == null))) | first | .id) as $id |
            finding("Scope creep for " + name + " approved as " + $id + " (" + .outside_deps_found + "). The refactoring is still owed in this change.";
                    "Under " + $id + ", propose the refactoring for this change — the shared base extracted into the module or file that owns it, applied to the constructs in this change — and draft the issue for the outside dependencies. Do not file anything.")
          end
        elif .step == "unknown" then
          finding("Deferral of " + name + " rejected: no deferral " + .approval_id + " is on record. " + .reason;
                  "Prove scope creep first, and get it approved.")
        elif .step == "proposal" then
          if .issue != "" then
            finding("Deferral of " + name + " rejected: an issue was filed before the refactoring and draft under " + .approval_id + " were approved. " + .reason;
                    "Propose the refactoring and draft the issue under " + .approval_id + "; file nothing yet.")
          elif (.refactor_ok | not) then
            finding("Proposal for " + name + " under " + .approval_id + " not approved: no acceptable refactoring for this change. " + .reason;
                    "Propose the refactoring for this change: extract the shared base into the module or file that owns it and apply it to the constructs in this change.")
          elif (.draft_ok | not) then
            finding("Proposal for " + name + " under " + .approval_id + " not approved: the issue draft is missing or does not name the construct, list the outside dependencies, and describe the refactoring. " + .reason;
                    "Give an issue draft that names " + name + ", lists the outside dependencies to migrate, and describes the refactoring they will move onto.")
          elif .verdict != "accept" then
            finding("Proposal for " + name + " under " + .approval_id + " not approved: " + .reason; "Address the reason.")
          else
            finding("Refactoring and issue draft for " + name + " under " + .approval_id + " approved. The refactoring is owed in this change.";
                    "Apply the refactoring in this change, then report it under " + .approval_id + ", with the issue redrafted if the fix changed anything. Do not file the issue yet.")
          end
        elif .step == "fix" then
          if .issue != "" then
            finding("Deferral of " + name + " rejected: an issue was filed before the fix under " + .approval_id + " was approved. " + .reason;
                    "Apply the refactoring, report it under " + .approval_id + " with no issue, and file only after the fix and draft are approved.")
          elif (.fix_ok | not) then
            finding("Fix for " + name + " under " + .approval_id + " not approved: " + .reason;
                    "Apply the approved refactoring in this change, then report it under " + .approval_id + ".")
          elif (.draft_ok | not) then
            finding("Fix for " + name + " under " + .approval_id + " approved, but the issue draft does not match it. " + .reason;
                    "Redraft the issue to match the applied fix and report it under " + .approval_id + ".")
          elif .verdict != "accept" then
            finding("Fix for " + name + " under " + .approval_id + " not approved: " + .reason; "Address the reason.")
          else
            finding("Fix and issue draft for " + name + " under " + .approval_id + " approved. The issue is still owed.";
                    "File the issue as approved, including the patch of the local fix and the details. Then give " + .approval_id + ", the issue link, and its text.")
          end
        elif .issue == "" then
          finding("Deferral of " + name + " under " + .approval_id + ": the issue is still owed. " + .reason;
                  "File the issue as approved, including the patch and details, and give " + .approval_id + ", the issue link, and its text.")
        elif (.issue_opened | not) then
          finding("Deferral of " + name + " rejected: the link Claude gave (" + .issue + ") could not be opened, so the claim is unproven. " + .reason;
                  "Give a link Codex can open, with the issue text.")
        elif (.issue_ok | not) then
          finding("Deferral of " + name + " rejected: the issue at " + .issue + " does not match the approved draft, or lacks the patch and details. " + .reason;
                  "Edit the issue to match the approved draft and include the patch of the local fix and the details.")
        elif .verdict != "accept" then
          finding("Deferral of " + name + " rejected: " + .reason; "Address the reason.")
        else empty end
      ]' <<< "$judged" > "$deferral_findings" 2>/dev/null \
    || { echo "  deferral pass: could not read the verdicts — handing back to you (see ${codex_log})"; exit 3; }
  echo "  deferral pass: $(jq 'length' "$deferral_raw") deferral(s) judged, $(jq 'length' "$deferral_findings") still open"

  # List each judged deferral with its id and the step it was judged at, so
  # Claude and the user can see whether a deferral moves forward or repeats. A
  # deferral approved at step 1 this round shows its new id.
  jq -r --argjson ap "$approvals" --argjson up "$updated" "${key_def}"'
      .[] | . as $d
      | (if $d.approval_id != "" then $d.approval_id
         else ($up | map(. as $u | select($u.file == $d.file and ($u.construct | construct_key) == ($d.construct | construct_key) and (([$ap[].id] | index($u.id)) == null))) | first | .id // "no id")
         end) as $id
      | "    \($id) · step: \($d.step) · \($d.file):\($d.line) · \($d.construct) · \($d.verdict)"' <<< "$judged" 2>/dev/null || true
}

# --- staged drafts (--drafts) ---
#
# With --drafts the change under review is the uncommitted change on disk plus
# every draft the staging hook (review-draft-hook.sh) saved in
# .web-xp-drafts/staged/. A draft is the full new content of one file, saved
# under the file's path in the worktree. All drafts go to Codex in one run, so a
# change that spans a CSS file and a JS file is one review.
#
# The loop for one change (one set of staged drafts) ends with a result:
#   - agree: Codex returns no findings.
#   - a question for the user: Claude created the ask-user marker, and this
#     run's findings are ready for the user (review-findings.sh): at least one
#     is a user decision, and none is a finding Claude can fix. Otherwise the
#     marker is removed and the loop goes on.
#   - the round limit: three counted rounds. A round counts only when a finding
#     from the previous round comes back (review-findings.sh). A user message or
#     a new turn does not reset the count; only a new change does.
# Every ending is decided after Codex runs on the drafts as they are now, so the
# findings the user sees come from a review of the version Claude applies.
# When the loop ends, each draft's hash is recorded in the state dir, so the
# staging hook lets the calls that apply the drafts reach the user's prompt. On
# every ending but agree, the drafts are recorded as "open" (not reviewed
# clean), and the user sees each open finding in Codex's words, labeled with
# its kind.

# Text added to Codex's prompts in drafts mode. Empty in the normal mode.
drafts_note=""

# Fill draft_paths with the path of each staged draft that is in scope, sorted,
# and draft_hashes with each draft's blob hash in the same order. Drafts that
# equal their file on disk were applied, so they are removed first.
collect_drafts() {
  local found in_scope rel
  draft_paths=()
  draft_hashes=()
  drafts_prune_applied "$top"
  [ -d "$staged_dir" ] || return 0
  found="$(mktemp)"
  in_scope="$(mktemp)"
  ( cd "$staged_dir" && find . -type f -print0 ) > "$found"
  # Turn "./css/a.css" into "css/a.css", then keep the in-scope paths. The
  # scope filter runs from the worktree root, as it does for files on disk.
  while IFS= read -r -d '' rel; do
    printf '%s\0' "${rel#./}"
  done < "$found" | sort -z | bash "$scope_filter" > "$in_scope"
  while IFS= read -r -d '' rel; do
    draft_paths+=("$rel")
    draft_hashes+=("$(git hash-object --no-filters "$staged_dir/$rel")")
  done < "$in_scope"
  rm -f "$found" "$in_scope"
}

# Succeeds when every draft still has the hash it had before Codex ran. Codex
# runs with -s workspace-write in the worktree, so it could change a draft.
drafts_unchanged() {
  local i=0 now
  while [ "$i" -lt "${#draft_paths[@]}" ]; do
    now="$(git hash-object --no-filters "$staged_dir/${draft_paths[$i]}" 2>/dev/null || true)"
    [ "$now" = "${draft_hashes[$i]}" ] || return 1
    i=$((i + 1))
  done
  return 0
}

# Append one unified diff per draft to the change file, from the file on disk
# (or nothing, for a new file) to the draft. Both labels name the target path,
# so a finding's file and line point at the file the draft will replace.
append_draft_diffs() {
  local rel old_file old_label rc
  for rel in "${draft_paths[@]}"; do
    old_file="$rel"
    old_label="a/$rel"
    if [ ! -f "$old_file" ]; then
      old_file=/dev/null
      old_label=/dev/null
    fi
    # diff exits 1 when the files differ, the normal case here. Above 1 is an
    # error.
    rc=0
    diff -u --label "$old_label" --label "b/$rel" "$old_file" "$staged_dir/$rel" >> "$diff_file" || rc=$?
    [ "$rc" -le 1 ] || return 1
  done
}

# Start this run's audit folder in .web-xp-drafts/reviews/ with a copy of
# each draft as reviewed. The folder is numbered by the run. The record says "did not complete" until the round
# ends, so a run that fails leaves that decision.
start_audit() {
  local rel
  review_dir="$(drafts_reviews_dir "$top")/$(date -u +%Y%m%dT%H%M%SZ)-round-${run}"
  mkdir -p "$review_dir/drafts"
  for rel in "${draft_paths[@]}"; do
    mkdir -p "$(dirname "$review_dir/drafts/$rel")"
    cp "$staged_dir/$rel" "$review_dir/drafts/$rel"
  done
  write_audit_record "did not complete"
}

# Write the run's record: time, run number, counted rounds, decision, and each
# file with the hash of its draft.
#   $1 decision
write_audit_record() {
  local i=0
  {
    printf 'time: %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    printf 'round: %s\n' "$run"
    printf 'counted rounds: %s\n' "$counted"
    printf 'decision: %s\n' "$1"
    printf 'files:\n'
    while [ "$i" -lt "${#draft_paths[@]}" ]; do
      printf '  %s %s\n' "${draft_paths[$i]}" "${draft_hashes[$i]}"
      i=$((i + 1))
    done
  } > "$review_dir/record.txt"
}

# Record each draft's hash with the loop's result, so the staging hook lets the
# calls that apply the drafts reach the user's prompt. "open" also saves the
# findings the user is to see with each prompt.
#   $1 status: clean or open, $2 file holding the open findings (for open)
record_loop_end() {
  local record i=0
  record="$(drafts_state_file "$top" drafts-reviewed)"
  mkdir -p "$(drafts_state_dir)"
  : > "$record"
  while [ "$i" -lt "${#draft_paths[@]}" ]; do
    printf '%s %s %s\n' "$1" "${draft_hashes[$i]}" "${draft_paths[$i]}" >> "$record"
    i=$((i + 1))
  done
  if [ "$1" = "open" ]; then
    cp "$2" "$(drafts_state_file "$top" drafts-open.json)"
  else
    rm -f "$(drafts_state_file "$top" drafts-open.json)"
  fi
}

# Tell Claude how to apply the drafts.
print_apply_steps() {
  echo "Apply each draft now: send one call per file whose result equals its draft — an Edit against the file on disk for an existing file, or a Write for a new file. Each call goes to the user's normal permission prompt."
  echo "Drafts: ${staged_dir}"
}

# End the loop with findings for the user: record the drafts as "open", print
# the findings, and tell Claude to apply the drafts and tell the user.
#   $1 why the loop ended, $2 file holding the open findings
end_loop_open() {
  cp "$2" "$review_dir/findings.json"
  write_audit_record "ended: $1"
  record_loop_end open "$2"
  cp "$2" "$out"
  echo "── Review loop ended: $1 ──"
  findings_for_user "$2"
  echo
  echo "The change is NOT reviewed clean. The user sees these findings, in Codex's words and labeled with their kind, with each apply prompt."
  print_apply_steps
  exit 0
}

# Before Codex runs: collect the drafts. The loop's endings are decided after
# Codex runs (finish_drafts_round), so the findings the user sees come from a
# review of the drafts as they are now.
prepare_drafts_round() {
  top="$(git rev-parse --show-toplevel)"
  cd "$top"
  staged_dir="$(drafts_staged_dir "$top")"
  rounds_file="$(drafts_state_file "$top" drafts-rounds)"
  runs_file="$(drafts_state_file "$top" drafts-runs)"
  last_file="$(drafts_state_file "$top" drafts-last.json)"
  collect_drafts
  if [ "${#draft_paths[@]}" -eq 0 ]; then
    echo "No staged drafts to review in ${staged_dir}."
    exit 2
  fi
  mkdir -p "$(drafts_state_dir)"
  [ -f "$last_file" ] || echo "[]" > "$last_file"

  counted="$(cat "$rounds_file" 2>/dev/null || echo 0)"
  [ "$counted" -ge 0 ] 2>/dev/null || counted=0
}

# Start a review round, after pre-commit-check passed: number the round and
# start its audit folder.
start_drafts_round() {
  local prev_runs
  prev_runs="$(cat "$runs_file" 2>/dev/null || echo 0)"
  [ "$prev_runs" -ge 0 ] 2>/dev/null || prev_runs=0
  run=$((prev_runs + 1))
  printf '%s\n' "$run" > "$runs_file"
  start_audit
}

# Text for Codex's prompts: which files are drafts and where to read them.
build_drafts_prompt_text() {
  local i=0 lines=""
  while [ "$i" -lt "${#draft_paths[@]}" ]; do
    lines="${lines}${draft_paths[$i]}  ${staged_dir}/${draft_paths[$i]}"$'\n'
    touched_files="${touched_files}"$'\n'"${draft_paths[$i]} (staged draft: read it from ${staged_dir}/${draft_paths[$i]})"
    i=$((i + 1))
  done
  drafts_note="
Some files in this change are staged drafts that are not on disk yet. Each line below gives the target path, then the draft path. Read the target's new content from the draft path. Resolve relative references in it (imports, url(), href, src) from the target path. Report findings against the target path, with line numbers in the draft. The diff holds the uncommitted change on disk first, then one diff per draft, from the target's current content to the draft. Do not change any file except the JSON file you are told to write.
${lines}"
}

# pre-commit-check runs on the drafts before each review round. It finds files
# by scanning the folder it runs in and skips gitignored paths, so it cannot see
# the drafts in .web-xp-drafts/. It runs instead in a temporary folder that
# holds each in-scope changed file at its path: the uncommitted file on disk,
# replaced by its draft when there is one. Files the change does not touch are
# not in the folder, so their old problems do not stop the review.
#
# When pre-commit-check reports a problem, no review round starts and Codex
# does not run. Claude gets the report to fix. The report is kept in
# .web-xp-drafts/reviews/<time>-pre-commit-check.txt.
run_pre_commit_check() {
  local check_dir changed rel rc report
  check_dir="$(mktemp -d)"
  changed="$(mktemp)"

  # The in-scope files changed on disk (tracked or new).
  { git diff --name-only -z HEAD 2>/dev/null; git ls-files --others --exclude-standard -z 2>/dev/null; } \
    | bash "$scope_filter" > "$changed"
  while IFS= read -r -d '' rel; do
    if [ -f "$rel" ]; then
      mkdir -p "$check_dir/$(dirname "$rel")"
      cp "$rel" "$check_dir/$rel"
    fi
  done < "$changed"

  # The drafts, in place of the files on disk.
  for rel in "${draft_paths[@]}"; do
    mkdir -p "$check_dir/$(dirname "$rel")"
    cp "$staged_dir/$rel" "$check_dir/$rel"
  done

  # Run it. Keep the report only when it reports problems.
  rc=0
  mkdir -p "$(drafts_reviews_dir "$top")"
  report="$(drafts_reviews_dir "$top")/$(date -u +%Y%m%dT%H%M%SZ)-pre-commit-check.txt"
  ( cd "$check_dir" && bash "$pre_commit_check" ) > "$report" 2>&1 || rc=$?
  rm -rf "$check_dir" "$changed"
  if [ "$rc" -eq 0 ]; then
    rm -f "$report"
    return 0
  fi

  echo "── pre-commit-check reported problems in the staged change. Codex did not run. ──"
  cat "$report"
  echo
  echo "Next steps:"
  echo "  - Fix each FAIL above: send a Write or Edit for the file; the hook applies it to the staged draft. Then run: bash ${script_dir}/code-loop.sh --drafts \"${top}\""
  echo "  - Codex reviews the drafts once pre-commit-check passes."
  exit 0
}

# After Codex runs: check the drafts were not changed, count the round, then
# end the loop or ask for the next round.
finish_drafts_round() {
  local count open_tmp returning
  if ! drafts_unchanged; then
    write_audit_record "failed: a draft changed during the review"
    echo "A staged draft changed while Codex reviewed it. The review is not valid — handing back to you. Stage the drafts again and re-run."
    exit 3
  fi
  cp "$out" "$review_dir/findings.json"
  count="$(jq 'length' "$out")"
  open_tmp="$(mktemp)"

  # Count this round only when a finding from the previous round came back.
  returning="$(findings_returning "$last_file" "$out")"
  if [ "$returning" -gt 0 ]; then
    counted=$((counted + 1))
    printf '%s\n' "$counted" > "$rounds_file"
  fi

  # Agree: no open findings.
  if [ "$count" -eq 0 ]; then
    echo "[]" > "$last_file"
    rm -f "$ask_marker"
    write_audit_record "clean"
    record_loop_end clean
    echo "── Review loop ended: Codex agrees — no findings (run ${run}) ──"
    print_apply_steps
    exit 0
  fi
  cp "$out" "$last_file"
  cp "$out" "$open_tmp"

  # A question for the user: the ask-user marker ends the loop only when this
  # run's findings are ready for the user (a user decision, and no finding
  # Claude can fix). The marker is used up either way.
  if [ -f "$ask_marker" ]; then
    rm -f "$ask_marker"
    if findings_ready_for_user "$out"; then
      end_loop_open "a question for the user" "$open_tmp"
    fi
    echo "  the ask-user marker was removed and did not end the loop: it ends the loop only when an open finding is a user decision and no open finding is one you can fix"
  fi

  # The round limit. A run after the limit was reached also ends here, with
  # the findings of this run.
  if [ "$counted" -ge "$findings_round_limit" ]; then
    end_loop_open "the round limit (${counted} counted rounds)" "$open_tmp"
  fi

  # Next round.
  rm -f "$(drafts_state_file "$top" drafts-reviewed)"
  write_audit_record "findings (${count})"
  echo
  echo "── Codex run ${run} on the staged drafts: ${count} finding(s); counted rounds: ${counted} of ${findings_round_limit} ──"
  findings_for_claude "$out"
  echo
  echo "Next steps:"
  echo "  - Fix each finding. Codex's proposed fix is under it. Send a Write or Edit for the file; the hook applies it to the staged draft. Then run: bash ${script_dir}/code-loop.sh --drafts \"${top}\""
  echo "  - If you think a finding is wrong, write a concrete reason to ${resp_file}: a quote from the standard, or a concrete case. Codex checks it next round."
  echo "  - If you object to a proposed fix because of its cost, first look for a cheaper fix that meets the rule, and apply it if there is one. If there is none, write the cost to ${resp_file} as facts Codex can check: added files, network requests, bytes, or other code the fix changes. Any other reason does not count."
  echo "  - To defer, follow the deferral steps in ${resp_file}, as in a normal review."
  echo "  - A finding marked as a user decision is the user's to decide. When every open finding is a user decision, a dispute Codex could not refute, or a trade-off, create ${ask_marker} and re-run: Codex reviews the drafts as they are now, the loop ends, and the user sees the open findings."
  echo "  - A round counts toward the limit of ${findings_round_limit} only when a finding from the previous round comes back."
  exit 0
}

# --- review ---

# Round tracking + state, shared with the Stop hook (review-stop-hook.sh). These
# files in the git dir record which change Codex last reviewed, how many findings
# it had, and the round number. The hook reads them to decide whether Claude may
# finish its turn. The change is built the same way in both places
# (review-diff.sh) and hashed the same way (raw bytes), so they agree on what
# "the same change" means.
gitdir="$(git rev-parse --git-dir 2>/dev/null || echo .git)"
round_file="${gitdir}/.web-xp-review-round"
hash_file="${gitdir}/.web-xp-review-hash"
findings_file="${gitdir}/.web-xp-review-findings"
# Claude's responses to findings are in a gitignored file at the worktree root,
# not in the git dir: Claude Code asks before every write under .git/, and
# install.sh lets Write and Edit change this one file without asking.
resp_file="$(git rev-parse --show-toplevel)/.web-xp-review-responses.md"
ask_marker="${gitdir}/.web-xp-review-ask-user"

# Codex's streamed reasoning goes to this log, and to the screen too unless
# REVIEW_LOOP_VERBOSE=0, so the rounds are visible as they run. The log is
# overwritten each run and is also consulted when a pass returns invalid JSON.
codex_log="${gitdir}/.web-xp-codex-last.log"
: > "$codex_log" 2>/dev/null || codex_log=/dev/null

# Send Codex's merged stdout+stderr to the log, and to the screen too when
# verbose (the default). Use as:  codex exec ... 2>&1 | show_codex
# pipefail is set, so the pipeline's exit status is Codex's own and callers read
# the exit code exactly as before. REVIEW_LOOP_VERBOSE=0 hides the stream (it
# still reaches the log) to keep an agent's context smaller.
# In drafts mode Claude runs this script in its own turn, so the stream is
# hidden by default to keep Claude's context small.
verbose_default=1
[ "$drafts_mode" -eq 1 ] && verbose_default=0
verbose="${REVIEW_LOOP_VERBOSE:-$verbose_default}"
show_codex() {
  if [ "$verbose" = "1" ]; then
    tee -a "$codex_log"
  else
    cat >> "$codex_log"
  fi
}

prev_round="$(cat "$round_file" 2>/dev/null || echo 0)"
[ "$prev_round" -ge 0 ] 2>/dev/null || prev_round=0
round=$((prev_round + 1))

# Drafts mode: collect the drafts and set this change's round. This can end the
# loop with no Codex run.
if [ "$drafts_mode" -eq 1 ]; then
  prepare_drafts_round
  run_pre_commit_check
  start_drafts_round
  echo "── Handoff to Codex · run ${run} — reviewing the staged drafts with your uncommitted change ──"
else
  echo "── Handoff to Codex · round ${round} — reviewing your uncommitted change (git diff HEAD plus any new files) ──"
fi
bash "$diff_builder" > "$diff_file" || { echo "could not build the change set (git error) — handing back to you"; exit 2; }
if [ "$drafts_mode" -eq 1 ]; then
  append_draft_diffs || { echo "could not build the diff of the staged drafts — handing back to you"; exit 2; }
  cp "$diff_file" "$review_dir/change.diff"
fi
# Hash the raw bytes, the same command the Stop hook uses, so the two never
# disagree because of input filters (e.g. core.autocrlf).
diff_hash="$(git hash-object --no-filters --stdin < "$diff_file")" || { echo "could not hash the change — handing back to you"; exit 2; }

# The in-scope app-code files the change touches — tracked changes plus new
# files, test code excluded — through the shared scope filter so this list, the
# hook's gate, and the change set all agree. Codex reads each in full to judge a
# touched construct as a whole.
{ git diff --name-only -z HEAD 2>/dev/null; git ls-files --others --exclude-standard -z 2>/dev/null; } \
  | bash "$scope_filter" > "$touched_tmp"
touched_files=""
while IFS= read -r -d '' f; do
  touched_files="${touched_files}${f}"$'\n'
done < "$touched_tmp"
touched_files="$(printf '%s' "$touched_files" | sort -u)"

# Discussion context fed to Codex alongside the change:
#   - the maintainer's settled decisions (prd/review-exclusions.md), so Codex
#     stops re-raising questions the user has already closed. Only a version the
#     maintainer approved counts as decisions; changes the agent made since go in
#     marked as not decisions (review-exclusions.sh);
#   - Claude's responses to the last round's findings (resp_file), so a dispute
#     or a request to explain a trigger is answered inside the loop, not through
#     a side channel. Deferrals in it are judged by the deferral pass below.
context=""
ledger_unapproved=0
if [ -f "$exclusions_ledger" ]; then
  if exclusions_is_approved .; then
    echo "  feeding Codex the maintainer's approved review-exclusions ledger"
  else
    ledger_unapproved=1
    echo "  the review-exclusions ledger has changes the maintainer has not approved; Codex sees them as not decisions"
  fi
  context="${context}
$(exclusions_context .)
"
fi
if [ -f "$resp_file" ]; then
  echo "  feeding Codex Claude's responses from the last round"
  context="${context}
In a prior round you raised findings. Claude has responded below. Re-review the current change accordingly: if you accept a response, do not re-raise that finding; if you still disagree, raise it again and address Claude's point; if Claude asks how a problem is reached, explain it in the finding's \"problem\". When Claude disputes a finding with a concrete reason (a quote from the standard or a concrete case), check that reason. If you can show it is wrong, raise the finding again and say why. If you cannot show it is wrong and still think the finding holds, raise it again with \"dispute\" set to \"unrefuted\". When Claude objects to your proposed fix because of its cost, the cost must be facts you can check: added files, network requests, bytes, or other code the fix changes. Check each fact. Then do one of three things: propose a cheaper fix that meets the rule (in \"fix\"); drop the finding; or keep it. Set \"dispute\" to \"trade-off\", with the confirmed cost facts in \"cost\", only when you confirmed the facts, no cheaper fix meets the rule, and you keep the finding. A reason that is not a quote from the standard, a concrete case, or a checkable cost does not count: raise the finding again with \"dispute\" empty.
$(cat "$resp_file")
"
fi
[ "$drafts_mode" -eq 1 ] && build_drafts_prompt_text

# General pass: the whole standard, over the whole change, judging each touched
# construct as a whole. Do NOT pre-fill a clean value — if Codex fails or writes
# nothing, the empty file fails validation and we hand back rather than certify
# a false "clean".
: > "$general"
general_rc=0
[ "$verbose" = "1" ] && echo "── Codex · reviewing the change ──"
codex exec --skip-git-repo-check -s workspace-write "Read ${standard}. The change under review is the unified diff in ${diff_file}. It touches these code files:
${touched_files}
${drafts_note}
Read each of those files in full from the working tree, then review the change against that standard. Apply Touched-Construct Ownership: for every construct the diff touches — a function, a component, a selector block — judge the WHOLE construct against the standard, not only the lines that changed, so a changed line left inside a nonconforming construct is caught. Do NOT flag constructs the diff does not touch, or the rest of a file; a construct touched only to update a reference (a renamed symbol's call sites, an import path) needs only that reference correct, not a whole-construct audit. Keep each fix proportionate and local — a rename, an extraction, a dead branch. A touched construct with no dependencies outside this task — no code outside this change that the fix would have to change — is brought into conformance in this change; do not offer to defer it. When a touched construct has dependencies outside this task, say in the finding's \"fix\" to extract the shared base into the module or file that owns it and apply it to the constructs in this change; only the other constructs may move onto it later, under a separate issue.
${context}
Write ONLY a JSON array to ${general}. Each element: {\"file\":\"\",\"line\":0,\"rule\":\"\",\"problem\":\"\",\"fix\":\"\",\"trigger\":\"\",\"dispute\":\"\",\"cost\":\"\"}. In \"fix\", state the fix you propose: the exact change to make, so Claude can apply it with the least work. In \"trigger\", only when whether the finding is a problem depends on the use-case or product intent, which is the user's decision, describe how it could happen in normal use, especially by accident; use \"\" for every finding Claude can fix by following the standard. In \"dispute\", use \"unrefuted\" or \"trade-off\" only as described for Claude's responses; otherwise \"\". In \"cost\", put the confirmed cost facts of a trade-off; otherwise \"\". Use [] when there are no violations. Put nothing else in that file." < /dev/null 2>&1 | show_codex || general_rc=$?
if [ "$general_rc" -ne 0 ]; then
  echo "general reviewer did not complete (exit ${general_rc}) — handing back to you (see ${codex_log})"
  exit 3
fi
valid_findings "$general" \
  || { echo "general reviewer did not return valid findings JSON — handing back to you (see ${codex_log})"; exit 3; }

# Deferral pass, then the naming pass, then merge all three into the findings
# file.
run_deferral_pass
run_naming_pass
jq -s '.[0] + .[1] + .[2]' "$general" "$deferral_findings" "$naming_findings" > "$out"

# Drafts mode ends here: it keeps its own state, apart from the on-disk review.
[ "$drafts_mode" -eq 1 ] && finish_drafts_round

count="$(jq 'length' "$out")"

# Record what Codex reviewed so the hook can gate Claude's finish on it.
echo "$round"     > "$round_file"     2>/dev/null || true
echo "$diff_hash" > "$hash_file"      2>/dev/null || true
echo "$count"     > "$findings_file"  2>/dev/null || true

if [ "$count" -eq 0 ]; then
  # A clean change ends the Stop hook's round count for it.
  rm -f "${gitdir}/.web-xp-review-blocks" 2>/dev/null || true
  echo "── Codex round ${round} response: clean — no findings ──"
  echo "Codex is satisfied. If you are confident the work meets the requirement, present it to the user."
  [ "$ledger_unapproved" -eq 1 ] && echo "The review-exclusions ledger has unapproved changes; finish.sh will not merge them. Show the user the ledger change and ask them to run ~/.web-xp/bin/web-xp-approve-exclusions in their own terminal; never write the approval yourself."
  exit 0
fi

echo
echo "── Codex round ${round} response: ${count} finding(s) ──"
findings_for_claude "$out"
echo
echo "Next steps:"
echo "  - Fix each finding. Codex's proposed fix is under it. Then run this script again (round $((round + 1)))."
echo "  - If you think a finding is wrong, write a concrete reason to ${resp_file}: a quote from the standard, or a concrete case. Codex checks it next round."
echo "  - To defer, in this order, each in ${resp_file}, each waiting for Codex's approval: prove scope creep, and nothing else (the dependencies outside this task, with file and line, that the fix would have to change); under the id Codex gives, propose the refactoring for this change and draft the issue; apply the local fix and refactor and report it under the id, with no issue; redraft the issue if the fix changed anything; then file the issue, including the patch and details, and give the id, the issue link, and its text. Codex opens the link to check it."
echo "  - For a finding whose answer depends on the use-case or product intent, do not fix or dismiss it yourself: describe how it could happen by accident, then create ${ask_marker} and stop to ask the user. Write their decision and the reason in prd/review-exclusions.md, then ask them to run ~/.web-xp/bin/web-xp-approve-exclusions in their own terminal. The entry has no effect until they do."
[ "$ledger_unapproved" -eq 1 ] && echo "  - The review-exclusions ledger has unapproved changes. Codex reviewed as if they were absent. Ask the user to run ~/.web-xp/bin/web-xp-approve-exclusions in their own terminal; never write the approval yourself."
exit 0
