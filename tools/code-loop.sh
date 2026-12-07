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
#   tools/code-loop.sh
#
# Reviews your uncommitted change — `git diff HEAD` plus untracked new code
# files — relative to the current commit. An optional first argument names the
# worktree to review; it defaults to the current directory.
#
# Output: prints the findings, and writes them as a JSON array to
# $REVIEW_LOOP_OUT (default ./review-findings.json) for Claude to read. Codex's
# own reasoning streams to the screen as it reviews, so each round is visible;
# set REVIEW_LOOP_VERBOSE=0 to hide it (it still goes to the per-worktree log).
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
# One fetch script per issue tracker, for the deferral pass.
trackers_dir="${script_dir}/issue-trackers"

# Optional first argument: the worktree to review. Default is the current
# directory. Everything below runs relative to it, so the review targets this
# worktree and its branch, not wherever the script was launched from. The
# sibling scripts above are located by this script's own path, so this cd does
# not affect them.
wt="${1:-}"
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
# shellcheck source=review-exclusions.sh
. "$exclusions_lib"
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
    grep -E '^\+[[:space:]]*\.' "$1" | grep -oE '\.[A-Za-z][-_A-Za-z0-9]*' | tr -d '.'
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
# reviewer that must judge it against Touched-Construct Ownership, in order:
#   - a construct with no dependencies outside this task is not deferrable; it
#     is brought into conformance in this change;
#   - a construct with dependencies outside this task: the shared base is
#     extracted into the module or file that owns it and applied to the
#     constructs in this change; only the other constructs may wait;
#   - what waits needs an issue, and the reviewer vets that issue's text.
# The script fetches each cited issue itself, so Claude cannot supply the text.
# It uses the project's tracker, named in prd/project.md as
# "issue-tracker: <name>" (default github), through the matching fetch script in
# tools/issue-trackers/. Only a shipped script can be chosen, and each fetches
# from the tracker itself. For a tracker Web XP does not ship, the user can set a
# command, outside the worktree, in ${state_dir}/<repo-key>.issue-view ({id} is
# replaced by the reference); it takes precedence. An issue that cannot be
# fetched counts as not filed.
# The script enforces the verdicts: a deferral the reviewer accepts is still
# rejected when any check failed, a reviewer failure or invalid output hands the
# review back, and every rejected deferral becomes a finding.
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

  # Fetch every issue the claims cite: GitHub URLs, #N, and tracker keys
  # such as GAR-56.
  local key view_cfg view_cmd tracker fetcher="" refs ref text issues=""
  key="$(exclusions_repo_key . 2>/dev/null || true)"
  view_cfg="$(exclusions_state_dir)/${key}.issue-view"
  view_cmd=""
  [ -n "$key" ] && [ -f "$view_cfg" ] && view_cmd="$(head -n 1 "$view_cfg")"
  if [ -z "$view_cmd" ]; then
    tracker="$(sed -n 's/^issue-tracker:[[:space:]]*\([^[:space:]]*\).*/\1/p' prd/project.md 2>/dev/null | head -n 1 || true)"
    tracker="${tracker:-github}"
    if [[ "$tracker" =~ ^[a-z][a-z0-9-]*$ ]] && [ -f "${trackers_dir}/${tracker}.sh" ]; then
      fetcher="${trackers_dir}/${tracker}.sh"
    else
      echo "  deferral pass: no fetch script for issue tracker '${tracker}'; cited issues count as not filed"
    fi
  fi
  refs="$(printf '%s' "$claims" \
    | grep -oE 'https://github\.com/[^[:space:])]+/issues/[0-9]+|#[0-9]+|\b[A-Z][A-Z0-9]+-[0-9]+\b' \
    | sort -u || true)"
  while IFS= read -r ref; do
    [ -n "$ref" ] || continue
    text=""
    if [ -n "$view_cmd" ]; then
      text="$(bash -c "${view_cmd//\{id\}/$ref}" 2>/dev/null || true)"
    elif [ -n "$fetcher" ]; then
      text="$(bash "$fetcher" "$ref" 2>/dev/null || true)"
    fi
    issues="${issues}
=== Issue ${ref} ===
${text:-NOT FOUND: the tracker returned nothing for this reference. Treat it as not filed.}
"
  done <<< "$refs"
  [ -n "$issues" ] || issues="(No issue reference was cited.)"

  : > "$deferral_raw"
  local deferral_rc=0
  [ "$verbose" = "1" ] && echo "  ── Codex · deferral pass ──"
  codex exec --skip-git-repo-check -s workspace-write "Read the section Touched-Construct Ownership in ${standard}. Below are Claude's statements about findings it has not fixed. Find every deferral in them: each place Claude leaves a finding or a nonconforming construct unfixed and says it is, or will be, handled later or elsewhere — deferred, pre-existing, out of scope, filed, a follow-up, a separate issue. Read the construct in the working tree. Judge each deferral in this order:
- outside_deps: does the construct have dependencies outside this task — code outside this change that the fix would have to change? List them in outside_deps_found, or leave it empty. If there are none, the deferral is invalid: the construct must be brought into conformance in this change. Push back: say what to fix here.
- shared_base_applied: if it has dependencies outside this task, has the shared base been extracted into the module or file that owns it and applied to the constructs in the current change? If not, the deferral is invalid. Only the other constructs may be left to move onto it later.
- issue_ok: the work that is left must be recorded in an issue. The texts of the cited issues, fetched from the tracker by the review script, are below; Claude did not supply them. The issue must exist, name the construct, describe the remaining work, and match what Claude says about it. A reference marked NOT FOUND is not filed.
Write ONLY a JSON array to ${deferral_raw}, one element per deferral: {\"file\":\"\",\"line\":0,\"construct\":\"\",\"claim\":\"Claude's words\",\"outside_deps\":false,\"outside_deps_found\":\"\",\"shared_base\":\"the shared base, or empty\",\"shared_base_applied\":false,\"issue\":\"the reference as cited, or empty\",\"issue_ok\":false,\"verdict\":\"accept\" or \"reject\",\"reason\":\"\"}. Use [] only when there is no deferral. Put nothing else in that file.

${claims}
Issues fetched from the tracker:
${issues}" < /dev/null 2>&1 | show_codex || deferral_rc=$?
  if [ "$deferral_rc" -ne 0 ]; then
    echo "  deferral pass: reviewer did not complete (exit ${deferral_rc}) — handing back to you (see ${codex_log})"
    exit 3
  fi
  jq -e 'type == "array" and all(.[];
      (.file | type == "string") and (.line | type == "number") and
      (.construct | type == "string") and (.claim | type == "string") and
      (.outside_deps | type == "boolean") and (.outside_deps_found | type == "string") and (.shared_base_applied | type == "boolean") and
      (.issue | type == "string") and (.issue_ok | type == "boolean") and
      (.verdict | type == "string") and (.reason | type == "string"))' "$deferral_raw" >/dev/null 2>&1 \
    || { echo "  deferral pass: reviewer did not return valid verdicts — handing back to you (see ${codex_log})"; exit 3; }
  # A deferral stands only when the construct has dependencies outside this
  # task, the shared base is applied in this change, the issue checks out, and
  # the reviewer accepted it.
  jq '[.[] | select((.outside_deps and .shared_base_applied and .issue_ok and .verdict == "accept") | not) | {
        file, line,
        rule: "Touched-Construct Ownership — deferral rejected",
        problem: ("Deferral of `" + .construct + "` rejected: " +
          (if (.outside_deps | not) then "it has no dependencies outside this task, so it is brought into conformance in this change. "
           elif (.shared_base_applied | not) then "it has dependencies outside this task (" + .outside_deps_found + "), and the shared base (" + .shared_base + ") is not yet extracted and applied to the constructs in this change. "
           elif (.issue_ok | not) then "the cited issue (" + (if .issue == "" then "none" else .issue end) + ") does not exist or does not record the remaining work. "
           else "" end) + .reason),
        fix: (if (.outside_deps | not) then "Fix `" + .construct + "` in this change, and withdraw the deferral."
              elif (.shared_base_applied | not) then "Extract " + .shared_base + " into the module or file that owns it and apply it to the constructs in this change; defer only the others."
              else "File an issue that names `" + .construct + "` and describes the remaining work, and cite it; or fix it in this change." end),
        trigger: ""
      }]' "$deferral_raw" > "$deferral_findings" 2>/dev/null \
    || { echo "  deferral pass: could not read the verdicts — handing back to you (see ${codex_log})"; exit 3; }
  echo "  deferral pass: $(jq 'length' "$deferral_raw") deferral(s) judged, $(jq 'length' "$deferral_findings") rejected"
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
resp_file="${gitdir}/.web-xp-review-responses.md"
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
verbose="${REVIEW_LOOP_VERBOSE:-1}"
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

echo "── Handoff to Codex · round ${round} — reviewing your uncommitted change (git diff HEAD plus any new files) ──"
bash "$diff_builder" > "$diff_file" || { echo "could not build the change set (git error) — handing back to you"; exit 2; }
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
In a prior round you raised findings. Claude has responded below. Re-review the current change accordingly: if you accept a response, do not re-raise that finding; if you still disagree, raise it again and address Claude's point; if Claude asks how a problem is reached, put a concrete accidental-trigger scenario in that finding's \"trigger\" field.
$(cat "$resp_file")
"
fi

# General pass: the whole standard, over the whole change, judging each touched
# construct as a whole. Do NOT pre-fill a clean value — if Codex fails or writes
# nothing, the empty file fails validation and we hand back rather than certify
# a false "clean".
: > "$general"
general_rc=0
[ "$verbose" = "1" ] && echo "── Codex · reviewing the change ──"
codex exec --skip-git-repo-check -s workspace-write "Read ${standard}. The change under review is the unified diff in ${diff_file}. It touches these code files:
${touched_files}
Read each of those files in full from the working tree, then review the change against that standard. Apply Touched-Construct Ownership: for every construct the diff touches — a function, a component, a selector block — judge the WHOLE construct against the standard, not only the lines that changed, so a changed line left inside a nonconforming construct is caught. Do NOT flag constructs the diff does not touch, or the rest of a file; a construct touched only to update a reference (a renamed symbol's call sites, an import path) needs only that reference correct, not a whole-construct audit. Keep each fix proportionate and local — a rename, an extraction, a dead branch. A touched construct with no dependencies outside this task — no code outside this change that the fix would have to change — is brought into conformance in this change; do not offer to defer it. When a touched construct has dependencies outside this task, say in the finding's \"fix\" to extract the shared base into the module or file that owns it and apply it to the constructs in this change; only the other constructs may move onto it later, under a separate issue.
${context}
Write ONLY a JSON array to ${general}. Each element: {\"file\":\"\",\"line\":0,\"rule\":\"\",\"problem\":\"\",\"fix\":\"\",\"trigger\":\"\"}. In \"trigger\", when a finding's seriousness depends on how it is reached, describe how it could happen in normal use, especially by accident; use \"\" for a clear-cut rule violation. Use [] when there are no violations. Put nothing else in that file." < /dev/null 2>&1 | show_codex || general_rc=$?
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

count="$(jq 'length' "$out")"

# Record what Codex reviewed so the hook can gate Claude's finish on it.
echo "$round"     > "$round_file"     2>/dev/null || true
echo "$diff_hash" > "$hash_file"      2>/dev/null || true
echo "$count"     > "$findings_file"  2>/dev/null || true

if [ "$count" -eq 0 ]; then
  echo "── Codex round ${round} response: clean — no findings ──"
  echo "Codex is satisfied. If you are confident the work meets the requirement, present it to the user."
  [ "$ledger_unapproved" -eq 1 ] && echo "The review-exclusions ledger has unapproved changes; finish.sh will not merge them. Show the user the ledger change and ask them to run ~/.web-xp/bin/web-xp-approve-exclusions in their own terminal; never write the approval yourself."
  exit 0
fi

echo
echo "── Codex round ${round} response: ${count} finding(s) ──"
jq -r '.[] | "  \(.file):\(.line) [\(.rule)] \(.problem)" + (if (.trigger // "") != "" then "\n      how it happens: " + .trigger else "" end)' "$out"
echo
echo "Next steps:"
echo "  - Fix each finding you agree with, then run this script again (round $((round + 1)))."
echo "  - To dispute a finding, or to ask how it is triggered, write your reasoning to ${resp_file} and re-run; Codex will reconsider and, if asked, describe the accidental-trigger scenario."
echo "  - For a finding whose answer depends on the use-case or product intent, do not fix or dismiss it yourself: describe how it could happen by accident, then create ${ask_marker} and stop to ask the user. Write their decision and the reason in prd/review-exclusions.md, then ask them to run ~/.web-xp/bin/web-xp-approve-exclusions in their own terminal. The entry has no effect until they do."
[ "$ledger_unapproved" -eq 1 ] && echo "  - The review-exclusions ledger has unapproved changes. Codex reviewed as if they were absent. Ask the user to run ~/.web-xp/bin/web-xp-approve-exclusions in their own terminal; never write the approval yourself."
exit 0
