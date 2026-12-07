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

@test "a deferral of a construct with no dependencies outside the task is rejected even if Codex accepts it" {
  make_repo "$TMP/p"
  make_codex_stub
  printf 'const b = 2;\n' >> "$TMP/p/a.js"
  printf 'Deferring the render refactor to GAR-99.\n' > "$TMP/p/.git/.web-xp-review-responses.md"
  run_loop DEFERRALS='[{"file":"a.js","line":2,"construct":"render","claim":"Deferring the render refactor","outside_deps":false,"outside_deps_found":"","shared_base":"","shared_base_applied":false,"issue":"GAR-99","issue_ok":true,"verdict":"accept","reason":""}]'
  [ "$status" -eq 0 ]
  assert_output_matches "1 finding"
  assert_output_matches "Deferral of .render. rejected: it has no dependencies outside this task"
}

@test "a construct with outside dependencies whose shared base is not applied in the change is rejected" {
  make_repo "$TMP/p"
  make_codex_stub
  printf 'const b = 2;\n' >> "$TMP/p/a.js"
  printf 'Deferring the card styles to GAR-99.\n' > "$TMP/p/.git/.web-xp-review-responses.md"
  run_loop DEFERRALS='[{"file":"a.css","line":1,"construct":".card","claim":"Deferring","outside_deps":true,"outside_deps_found":"list.js uses .card","shared_base":"the card base rule","shared_base_applied":false,"issue":"GAR-99","issue_ok":true,"verdict":"reject","reason":"extract it first"}]'
  [ "$status" -eq 0 ]
  assert_output_matches "dependencies outside this task \\(list.js uses .card\\)"
}

@test "a deferral with a valid shared base and a vetted issue stands" {
  make_repo "$TMP/p"
  make_codex_stub
  printf 'const b = 2;\n' >> "$TMP/p/a.js"
  printf 'Deferring the other card users to GAR-99.\n' > "$TMP/p/.git/.web-xp-review-responses.md"
  run_loop DEFERRALS='[{"file":"a.css","line":1,"construct":".card","claim":"Deferring","outside_deps":true,"outside_deps_found":"list.js uses .card","shared_base":"the card base rule","shared_base_applied":true,"issue":"GAR-99","issue_ok":true,"verdict":"accept","reason":""}]'
  [ "$status" -eq 0 ]
  assert_output_matches "clean"
}

@test "the deferral pass fetches cited issues with the user's command, not Claude's text" {
  make_repo "$TMP/p"
  make_codex_stub
  printf 'const b = 2;\n' >> "$TMP/p/a.js"
  printf 'Deferred to GAR-99 and GAR-100.\n' > "$TMP/p/.git/.web-xp-review-responses.md"
  key="$(printf '%s' "$TMP/p" | tr '/' '%')"
  mkdir -p "$WEB_XP_STATE_DIR"
  printf '[ "{id}" = GAR-99 ] && echo "Decompose render into named functions"\n' > "$WEB_XP_STATE_DIR/$key.issue-view"
  run_loop
  [ "$status" -eq 0 ]
  run cat "$TMP/prompt"
  assert_output_matches "=== Issue GAR-99 ===.Decompose render into named functions"
  assert_output_matches "=== Issue GAR-100 ===.NOT FOUND"
}

@test "the deferral pass fetches Linear issues through the shipped script when the project names linear" {
  make_repo "$TMP/p"
  make_codex_stub
  printf 'const b = 2;\n' >> "$TMP/p/a.js"
  printf 'issue-tracker: linear\n' > "$TMP/p/prd/project.md"
  printf 'Deferred to GAR-99 and GAR-100.\n' > "$TMP/p/.git/.web-xp-review-responses.md"
  # A stub curl standing in for Linear's API: GAR-99 exists, others do not.
  cat > "$TMP/bin/curl" <<'EOF'
#!/usr/bin/env bash
case "$*" in
  *GAR-99*) echo '{"data":{"issue":{"identifier":"GAR-99","title":"Decompose render","state":{"name":"Todo"},"description":"Split render into named functions."}}}' ;;
  *) echo '{"data":{"issue":null}}' ;;
esac
EOF
  chmod +x "$TMP/bin/curl"
  run_loop LINEAR_API_KEY=test-key
  [ "$status" -eq 0 ]
  run cat "$TMP/prompt"
  assert_output_matches "=== Issue GAR-99 ===.Title: GAR-99 Decompose render.State: Todo.Split render into named functions"
  assert_output_matches "=== Issue GAR-100 ===.NOT FOUND"
}

@test "the deferral pass fetches GitHub issues with gh by default" {
  make_repo "$TMP/p"
  make_codex_stub
  printf 'const b = 2;\n' >> "$TMP/p/a.js"
  printf 'Deferred to #12.\n' > "$TMP/p/.git/.web-xp-review-responses.md"
  cat > "$TMP/bin/gh" <<'EOF'
#!/usr/bin/env bash
[ "$1 $2 $3" = "issue view 12" ] && printf 'Title: Split the card styles\nState: OPEN\nMove the shared base.\n' && exit 0
exit 1
EOF
  chmod +x "$TMP/bin/gh"
  run_loop
  [ "$status" -eq 0 ]
  run cat "$TMP/prompt"
  assert_output_matches "=== Issue #12 ===.Title: Split the card styles"
}

@test "a tracker with no shipped fetch script counts cited issues as not filed" {
  make_repo "$TMP/p"
  make_codex_stub
  printf 'const b = 2;\n' >> "$TMP/p/a.js"
  printf 'issue-tracker: ../../evil\n' > "$TMP/p/prd/project.md"
  printf 'Deferred to GAR-99.\n' > "$TMP/p/.git/.web-xp-review-responses.md"
  run_loop
  [ "$status" -eq 0 ]
  assert_output_matches "no fetch script for issue tracker"
  run cat "$TMP/prompt"
  assert_output_matches "=== Issue GAR-99 ===.NOT FOUND"
}

@test "the Linear fetch script prints nothing and fails for a missing issue or a non-Linear reference" {
  mkdir -p "$TMP/bin"
  printf '#!/usr/bin/env bash\necho %s\n' "'{\"data\":{\"issue\":null}}'" > "$TMP/bin/curl"
  chmod +x "$TMP/bin/curl"
  run env PATH="$TMP/bin:$PATH" LINEAR_API_KEY=k bash "$REPO_ROOT/tools/issue-trackers/linear.sh" GAR-1
  [ "$status" -ne 0 ]
  [ -z "$output" ]
  run env PATH="$TMP/bin:$PATH" LINEAR_API_KEY=k bash "$REPO_ROOT/tools/issue-trackers/linear.sh" '#12'
  [ "$status" -ne 0 ]
  [ -z "$output" ]
}

@test "invalid deferral verdicts hand the review back" {
  make_repo "$TMP/p"
  make_codex_stub
  printf 'const b = 2;\n' >> "$TMP/p/a.js"
  printf 'Deferred.\n' > "$TMP/p/.git/.web-xp-review-responses.md"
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
  [ "$(jq '.permissions.deny | length' "$s")" -eq 3 ]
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
  jq -e '.permissions.deny == ["Bash(rm -rf *)"] and .autoMode.soft_deny == ["$defaults"]' "$s"
}
