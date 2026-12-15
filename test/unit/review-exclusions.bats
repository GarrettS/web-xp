#!/usr/bin/env bats
#
# The review-exclusions ledger counts as the maintainer's decisions only in a
# version the user approved. The code-loop marks unapproved changes as not
# decisions, finish.sh refuses to merge them, the approval command refuses to run
# without a terminal, and install.sh adds the permission rules that keep the
# agent from approving its own exclusions.

load 'test_helper'

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  LIB="$REPO_ROOT/tools/review-exclusions.sh"
  LOOP="$REPO_ROOT/tools/code-loop.sh"
  FINISH="$REPO_ROOT/tools/finish.sh"
  APPROVE="$REPO_ROOT/bin/web-xp-approve-exclusions"
  INSTALL="$REPO_ROOT/bin/install.sh"
  UNINSTALL="$REPO_ROOT/bin/uninstall.sh"  # copied before running; see its test
  TMP="$(cd "$(mktemp -d)" && pwd -P)"
  export WEB_XP_STATE_DIR="$TMP/state"
}

teardown() { rm -rf "$TMP"; }

git_t() { git -c user.email=t@t -c user.name=t "$@"; }

# A repo on main with one app file and a committed ledger holding one entry.
make_repo() {
  local d="$1"; mkdir -p "$d/prd"
  git -C "$d" init -q
  git -C "$d" symbolic-ref HEAD refs/heads/main
  : > "$d/CLAUDE.md"
  printf 'const a = 1;\n' > "$d/a.js"
  printf 'Settled: keep the a constant.\n' > "$d/prd/review-exclusions.md"
  git_t -C "$d" add -A
  git_t -C "$d" commit -qm base
}

lib() { bash -c '. "$1"; shift; "$@"' _ "$LIB" "$@"; }

@test "a ledger with no approval goes to the reviewer as not decisions" {
  make_repo "$TMP/p"
  run lib exclusions_context "$TMP/p"
  [ "$status" -eq 0 ]
  assert_output_not_matches "maintainer has decided"
  assert_output_matches "NOT approved"
  assert_output_matches "\+Settled: keep the a constant"
}

@test "an approved ledger goes to the reviewer as the maintainer's decisions" {
  make_repo "$TMP/p"
  lib exclusions_record_approval "$TMP/p"
  run lib exclusions_context "$TMP/p"
  [ "$status" -eq 0 ]
  assert_output_matches "maintainer has decided"
  assert_output_not_matches "NOT approved"
  assert_output_matches "Settled: keep the a constant"
}

@test "an entry added after approval is marked as not a decision" {
  make_repo "$TMP/p"
  lib exclusions_record_approval "$TMP/p"
  printf 'Deferred: the user chose to defer the refactor.\n' >> "$TMP/p/prd/review-exclusions.md"
  run lib exclusions_context "$TMP/p"
  [ "$status" -eq 0 ]
  assert_output_matches "maintainer has decided"
  assert_output_matches "NOT approved"
  assert_output_matches "\+Deferred: the user chose to defer the refactor"
}

@test "worktrees of one repo share approvals" {
  make_repo "$TMP/p"
  lib exclusions_record_approval "$TMP/p"
  git -C "$TMP/p" worktree add -q -b feat "$TMP/feat"
  run lib exclusions_is_approved "$TMP/feat"
  [ "$status" -eq 0 ]
}

# A stub codex: append each prompt to $CAPTURE, then write the named output
# file: $DEFERRALS for the deferral pass (default []), [] for the others.
make_codex_stub() {
  mkdir -p "$TMP/bin"
  cat > "$TMP/bin/codex" <<'EOF'
#!/usr/bin/env bash
prompt="${@: -1}"
printf '%s\n' "$prompt" >> "$CAPTURE"
printf '%s\n' "${*:1:$#-1}" >> "$CAPTURE.args"
f="$(printf '%s' "$prompt" | grep -oE 'JSON array to [^ ]+' | head -1 | sed 's/^JSON array to //; s/[.;,]$//')"
case "$prompt" in
  *"Find every deferral"*) printf '%s\n' "${DEFERRALS:-[]}" > "$f" ;;
  *) echo '[]' > "$f" ;;
esac
EOF
  chmod +x "$TMP/bin/codex"
  : > "$TMP/cg.md"
}

run_loop() {
  run env PATH="$TMP/bin:$PATH" CAPTURE="$TMP/prompt" WEB_XP_CG="$TMP/cg.md" \
    REVIEW_LOOP_OUT="$TMP/out.json" REVIEW_LOOP_VERBOSE=0 "$@" bash "$LOOP" "$TMP/p"
}

@test "code-loop gives Codex unapproved entries as not decisions and tells Claude to ask" {
  make_repo "$TMP/p"
  make_codex_stub
  printf 'Deferred: filed as its own issue.\n' >> "$TMP/p/prd/review-exclusions.md"
  printf 'const b = 2;\n' >> "$TMP/p/a.js"
  run_loop
  [ "$status" -eq 0 ]
  assert_output_matches "web-xp-approve-exclusions"
  run cat "$TMP/prompt"
  assert_output_matches "NOT approved"
  assert_output_matches "\+Deferred: filed as its own issue"
  assert_output_not_matches "maintainer has decided"
}

# A deferral verdict with defaults; pass jq assignments to override fields.
verdict() {
  jq -cn "[{file:\"a.css\",line:1,construct:\".card\",claim:\"defer\",approval_id:\"\",outside_deps:false,outside_deps_found:\"\",draft_given:false,refactor:\"\",refactor_ok:false,fix_ok:false,draft:\"\",draft_ok:false,issue:\"\",issue_opened:false,issue_ok:false,verdict:\"accept\",reason:\"\"} | $1]"
}

# Run one round with a deferral in the responses and the given verdict.
defer_round() {
  printf 'const b = 2;\n' >> "$TMP/p/a.js"
  printf 'Deferral.\n' > "$TMP/p/.web-xp-review-responses.md"
  run_loop DEFERRALS="$1"
}

approvals_file() { printf '%s/%s.deferral-approvals.json' "$WEB_XP_STATE_DIR" "$(printf '%s' "$TMP/p" | tr '/' '%')"; }
record() { mkdir -p "$WEB_XP_STATE_DIR"; printf '%s\n' "$1" > "$(approvals_file)"; }

AT_PROPOSAL='[{"id":"D1","file":"a.css","construct":".card","scope_approved":true}]'
AT_FIX='[{"id":"D1","file":"a.css","construct":".card","scope_approved":true,"proposal_approved":true}]'
AT_ISSUE='[{"id":"D1","file":"a.css","construct":".card","scope_approved":true,"proposal_approved":true,"fix_confirmed":true}]'

@test "step 1: a deferral with no scope creep is rejected and records nothing" {
  make_repo "$TMP/p"; make_codex_stub
  defer_round "$(verdict '.')"
  [ "$status" -eq 0 ]
  assert_output_matches "no dependencies outside this task, so there is no scope creep"
  [ ! -f "$(approvals_file)" ]
}

@test "step 1: a refactoring or draft given before the scope is approved is rejected" {
  make_repo "$TMP/p"; make_codex_stub
  defer_round "$(verdict '.outside_deps=true | .outside_deps_found="list.js:4" | .draft_given=true')"
  [ "$status" -eq 0 ]
  assert_output_matches "a refactoring or issue draft was given before the scope was approved"
  [ ! -f "$(approvals_file)" ]
}

@test "step 1: approved scope creep is recorded with an id, and the refactoring is still owed" {
  make_repo "$TMP/p"; make_codex_stub
  defer_round "$(verdict '.outside_deps=true | .outside_deps_found="list.js:4 uses .card"')"
  [ "$status" -eq 0 ]
  assert_output_matches "Scope creep for .\.card. approved as D1 \(list.js:4 uses .card\)"
  assert_output_not_matches "clean"
  jq -e '.[0].id == "D1" and .[0].scope_approved == true and .[0].outside_deps == "list.js:4 uses .card" and (.[0].proposal_approved | not)' "$(approvals_file)"
}

@test "an issue filed before the scope is approved is rejected" {
  make_repo "$TMP/p"; make_codex_stub
  defer_round "$(verdict '.outside_deps=true | .outside_deps_found="list.js:4" | .issue="https://example.test/issues/9"')"
  [ "$status" -eq 0 ]
  assert_output_matches "an issue was filed before the scope was approved"
  [ ! -f "$(approvals_file)" ]
}

@test "an id the script did not record is rejected" {
  make_repo "$TMP/p"; make_codex_stub
  defer_round "$(verdict '.approval_id="D7" | .refactor_ok=true | .draft_ok=true')"
  [ "$status" -eq 0 ]
  assert_output_matches "no deferral D7 is on record"
}

@test "steps 2 and 3: a proposal with no acceptable refactoring is not approved" {
  make_repo "$TMP/p"; make_codex_stub; record "$AT_PROPOSAL"
  defer_round "$(verdict '.approval_id="D1" | .draft_ok=true')"
  [ "$status" -eq 0 ]
  assert_output_matches "no acceptable refactoring for this change"
}

@test "steps 2 and 3: a proposal with no acceptable issue draft is not approved" {
  make_repo "$TMP/p"; make_codex_stub; record "$AT_PROPOSAL"
  defer_round "$(verdict '.approval_id="D1" | .refactor_ok=true')"
  [ "$status" -eq 0 ]
  assert_output_matches "the issue draft is missing"
}

@test "steps 2 and 3: an approved proposal is recorded, and the refactoring is owed" {
  make_repo "$TMP/p"; make_codex_stub; record "$AT_PROPOSAL"
  defer_round "$(verdict '.approval_id="D1" | .refactor="extract the card base rule into card.css" | .refactor_ok=true | .draft="Migrate list.js onto the card base rule" | .draft_ok=true')"
  [ "$status" -eq 0 ]
  assert_output_matches "Refactoring and issue draft for .\.card. under D1 approved"
  jq -e '.[0].proposal_approved == true and .[0].refactor == "extract the card base rule into card.css" and .[0].draft == "Migrate list.js onto the card base rule"' "$(approvals_file)"
}

@test "an issue filed before the proposal is approved is rejected" {
  make_repo "$TMP/p"; make_codex_stub; record "$AT_PROPOSAL"
  defer_round "$(verdict '.approval_id="D1" | .refactor_ok=true | .draft_ok=true | .issue="https://example.test/issues/9"')"
  [ "$status" -eq 0 ]
  assert_output_matches "an issue was filed before the refactoring and draft under D1 were approved"
}

@test "step 5: a fix report whose fix is not approved stays open" {
  make_repo "$TMP/p"; make_codex_stub; record "$AT_FIX"
  defer_round "$(verdict '.approval_id="D1" | .draft_ok=true | .reason="the base rule is not applied to list.css"')"
  [ "$status" -eq 0 ]
  assert_output_matches "Fix for .\.card. under D1 not approved"
}

@test "step 6: a fix that changed things needs a redrafted issue" {
  make_repo "$TMP/p"; make_codex_stub; record "$AT_FIX"
  defer_round "$(verdict '.approval_id="D1" | .fix_ok=true')"
  [ "$status" -eq 0 ]
  assert_output_matches "the issue draft does not match it"
  run jq -e '.[0].fix_confirmed' "$(approvals_file)"
  [ "$status" -ne 0 ]
}

@test "steps 5 and 6: an approved fix and draft are recorded, and the issue is still owed" {
  make_repo "$TMP/p"; make_codex_stub; record "$AT_FIX"
  defer_round "$(verdict '.approval_id="D1" | .fix_ok=true | .refactor="card base rule in card.css, used by a.css" | .draft="final draft" | .draft_ok=true')"
  [ "$status" -eq 0 ]
  assert_output_matches "under D1 approved. The issue is still owed"
  assert_output_not_matches "clean"
  jq -e '.[0].fix_confirmed == true and .[0].fix == "card base rule in card.css, used by a.css" and .[0].draft == "final draft"' "$(approvals_file)"
}

@test "an issue filed before the fix is approved is rejected" {
  make_repo "$TMP/p"; make_codex_stub; record "$AT_FIX"
  defer_round "$(verdict '.approval_id="D1" | .fix_ok=true | .draft_ok=true | .issue="https://example.test/issues/9" | .issue_opened=true | .issue_ok=true')"
  [ "$status" -eq 0 ]
  assert_output_matches "an issue was filed before the fix under D1 was approved"
}

@test "step 7: an issue link Codex could not open is rejected even if Codex accepts it" {
  make_repo "$TMP/p"; make_codex_stub; record "$AT_ISSUE"
  defer_round "$(verdict '.approval_id="D1" | .issue="https://example.test/issues/9" | .issue_ok=true')"
  [ "$status" -eq 0 ]
  assert_output_matches "could not be opened, so the claim is unproven"
}

@test "step 7: an issue that does not match the approved draft or lacks the patch is rejected" {
  make_repo "$TMP/p"; make_codex_stub; record "$AT_ISSUE"
  defer_round "$(verdict '.approval_id="D1" | .issue="https://example.test/issues/9" | .issue_opened=true')"
  [ "$status" -eq 0 ]
  assert_output_matches "does not match the approved draft, or lacks the patch and details"
}

@test "step 7: a filed issue that matches the approved draft and includes the patch completes the deferral" {
  make_repo "$TMP/p"; make_codex_stub; record "$AT_ISSUE"
  defer_round "$(verdict '.approval_id="D1" | .issue="https://example.test/issues/9" | .issue_opened=true | .issue_ok=true')"
  [ "$status" -eq 0 ]
  assert_output_matches "clean"
}

@test "an uncited deferral already on record is judged at its next step and gets no new id" {
  make_repo "$TMP/p"; make_codex_stub; record "$AT_PROPOSAL"
  defer_round "$(verdict '.outside_deps=true | .outside_deps_found="list.js:4"')"
  [ "$status" -eq 0 ]
  assert_output_matches "under D1 not approved: no acceptable refactoring"
  assert_output_not_matches "approved as D2"
  jq -e 'length == 1' "$(approvals_file)"
}

@test "a construct named with the same words in another order or case matches its record" {
  make_repo "$TMP/p"; make_codex_stub
  record '[{"id":"D1","file":"a.css","construct":"photo-component selectors","scope_approved":true}]'
  defer_round "$(verdict '.construct="Selectors, Photo component" | .outside_deps=true | .outside_deps_found="list.js:4"')"
  [ "$status" -eq 0 ]
  assert_output_matches "under D1"
  jq -e 'length == 1' "$(approvals_file)"
}

@test "a construct in another file does not match a record" {
  make_repo "$TMP/p"; make_codex_stub; record "$AT_PROPOSAL"
  defer_round "$(verdict '.file="b.css" | .outside_deps=true | .outside_deps_found="list.js:4"')"
  [ "$status" -eq 0 ]
  assert_output_matches "approved as D2"
  jq -e 'length == 2' "$(approvals_file)"
}

@test "two matching step-1 deferrals in one round record one id" {
  make_repo "$TMP/p"; make_codex_stub
  defer_round "$(jq -cn --argjson a "$(verdict '.outside_deps=true | .outside_deps_found="list.js:4"')" \
    --argjson b "$(verdict '.construct=".Card" | .outside_deps=true | .outside_deps_found="list.js:4"')" '$a + $b')"
  [ "$status" -eq 0 ]
  jq -e 'length == 1 and .[0].id == "D1"' "$(approvals_file)"
}

@test "the deferral pass lists each deferral with its id and step" {
  make_repo "$TMP/p"; make_codex_stub; record "$AT_PROPOSAL"
  defer_round "$(verdict '.approval_id="D1" | .draft_ok=true')"
  [ "$status" -eq 0 ]
  assert_output_matches "D1 · step: proposal · a.css:1 · .card"
}

@test "only the deferral pass runs Codex with network access" {
  make_repo "$TMP/p"
  make_codex_stub
  printf 'const b = 2;\n' >> "$TMP/p/a.js"
  printf 'Deferred.\n' > "$TMP/p/.web-xp-review-responses.md"
  run_loop
  [ "$status" -eq 0 ]
  [ "$(grep -c 'network_access=true' "$TMP/prompt.args")" -eq 1 ]
  [ "$(wc -l < "$TMP/prompt.args")" -eq 2 ]
  run cat "$TMP/prompt"
  assert_output_matches "open the link Claude gives yourself"
}

@test "invalid deferral verdicts hand the review back" {
  make_repo "$TMP/p"
  make_codex_stub
  printf 'const b = 2;\n' >> "$TMP/p/a.js"
  printf 'Deferred.\n' > "$TMP/p/.web-xp-review-responses.md"
  run_loop DEFERRALS='[{"file":"a.js","verdict":"accept"}]'
  [ "$status" -eq 3 ]
  assert_output_matches "did not return valid verdicts"
}

@test "the approval command refuses to run without a terminal" {
  make_repo "$TMP/p"
  run bash "$APPROVE" "$TMP/p" < /dev/null
  [ "$status" -eq 2 ]
  assert_output_matches "your own terminal"
  [ ! -e "$WEB_XP_STATE_DIR" ]
}

@test "finish refuses a branch whose ledger change is not approved" {
  make_repo "$TMP/p"
  git -C "$TMP/p" worktree add -q -b feat "$TMP/feat"
  printf 'Deferred: the user chose to defer.\n' >> "$TMP/feat/prd/review-exclusions.md"
  git_t -C "$TMP/feat" commit -qam ledger
  run bash "$FINISH" "$TMP/feat"
  [ "$status" -eq 2 ]
  assert_output_matches "has not approved"
  assert_dir_exists "$TMP/feat"
  [ "$(git -C "$TMP/p" rev-parse main)" != "$(git -C "$TMP/p" rev-parse feat)" ]
}

@test "finish merges a ledger change once it is approved" {
  make_repo "$TMP/p"
  git -C "$TMP/p" worktree add -q -b feat "$TMP/feat"
  printf 'Settled: the user decided this.\n' >> "$TMP/feat/prd/review-exclusions.md"
  git_t -C "$TMP/feat" commit -qam ledger
  lib exclusions_record_approval "$TMP/feat"
  run bash "$FINISH" "$TMP/feat"
  [ "$status" -eq 0 ]
  [ ! -d "$TMP/feat" ]
}

@test "finish needs no approval for a branch that leaves the ledger alone" {
  make_repo "$TMP/p"
  git -C "$TMP/p" worktree add -q -b feat "$TMP/feat"
  printf 'const c = 3;\n' >> "$TMP/feat/a.js"
  git_t -C "$TMP/feat" commit -qam code
  run bash "$FINISH" "$TMP/feat"
  [ "$status" -eq 0 ]
}

@test "install adds the permission rules once and keeps existing entries" {
  mkdir -p "$TMP/home/.claude"
  printf '{"permissions":{"deny":["Bash(rm -rf *)"]},"autoMode":{"soft_deny":["$defaults","my rule"]}}\n' \
    > "$TMP/home/.claude/settings.json"
  run env HOME="$TMP/home" WEB_XP_MANIFEST_PATH="$TMP/manifest.txt" bash "$INSTALL"
  [ "$status" -eq 0 ]
  run env HOME="$TMP/home" WEB_XP_MANIFEST_PATH="$TMP/manifest.txt" bash "$INSTALL"
  [ "$status" -eq 0 ]
  s="$TMP/home/.claude/settings.json"
  [ "$(jq '.permissions.deny | length' "$s")" -eq 5 ]
  jq -e '.permissions.deny | index("Edit(**/.web-xp-drafts/**)") and index("Write(**/.web-xp-drafts/**)")' "$s"
  jq -e '.permissions.allow == ["Edit(**/.web-xp-review-responses.md)", "Write(**/.web-xp-review-responses.md)"]' "$s"
  jq -e '.permissions.deny | index("Bash(rm -rf *)") and index("Edit(~/.web-xp/state/**)") and index("Bash(*web-xp-approve-exclusions*)")' "$s"
  [ "$(jq '.autoMode.soft_deny | length' "$s")" -eq 3 ]
  jq -e '.autoMode.soft_deny | index("$defaults") == 0 and index("my rule") == 1' "$s"
}

@test "install keeps the built-in soft-deny list when settings have none" {
  run env HOME="$TMP/home" WEB_XP_MANIFEST_PATH="$TMP/manifest.txt" bash "$INSTALL"
  [ "$status" -eq 0 ]
  jq -e '.autoMode.soft_deny[0] == "$defaults" and (.autoMode.soft_deny | length) == 2' "$TMP/home/.claude/settings.json"
}

@test "uninstall removes only the permission rules install added" {
  mkdir -p "$TMP/home/.claude"
  printf '{"permissions":{"deny":["Bash(rm -rf *)"]},"autoMode":{"soft_deny":["$defaults"]}}\n' \
    > "$TMP/home/.claude/settings.json"
  env HOME="$TMP/home" WEB_XP_MANIFEST_PATH="$TMP/manifest.txt" bash "$INSTALL" >/dev/null
  # uninstall deletes the install it runs from, so run a copy in a throwaway
  # install, never the repo's own script.
  mkdir -p "$TMP/home/.web-xp/bin"
  cp "$UNINSTALL" "$TMP/home/.web-xp/bin/uninstall.sh"
  : > "$TMP/home/skill.md"
  printf '# web-xp-manifest-v1\n%s\n' "$TMP/home/skill.md" > "$TMP/home/.web-xp/web-xp-manifest.txt"
  run bash -c "printf 'y\n' | HOME='$TMP/home' WEB_XP_MANIFEST_PATH='$TMP/home/.web-xp/web-xp-manifest.txt' bash '$TMP/home/.web-xp/bin/uninstall.sh'"
  [ "$status" -eq 0 ]
  [ ! -e "$TMP/home/.web-xp" ]
  s="$TMP/home/.claude/settings.json"
  jq -e '.permissions.deny == ["Bash(rm -rf *)"] and .autoMode.soft_deny == ["$defaults"] and .permissions.allow == null' "$s"
}
