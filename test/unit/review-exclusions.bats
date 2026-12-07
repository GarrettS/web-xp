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

@test "code-loop gives Codex unapproved entries as not decisions and tells Claude to ask" {
  make_repo "$TMP/p"
  printf 'Deferred: filed as its own issue.\n' >> "$TMP/p/prd/review-exclusions.md"
  printf 'const b = 2;\n' >> "$TMP/p/a.js"
  : > "$TMP/cg.md"
  mkdir -p "$TMP/bin"
  # A stub codex: record the prompt, then write a clean result to the file the
  # prompt names.
  cat > "$TMP/bin/codex" <<'EOF'
#!/usr/bin/env bash
prompt="${@: -1}"
printf '%s\n' "$prompt" >> "$CAPTURE"
f="$(printf '%s' "$prompt" | grep -oE 'JSON array to [^ ]+' | head -1 | sed 's/^JSON array to //; s/[.;]$//')"
echo '[]' > "$f"
EOF
  chmod +x "$TMP/bin/codex"
  run env PATH="$TMP/bin:$PATH" CAPTURE="$TMP/prompt" WEB_XP_CG="$TMP/cg.md" \
    REVIEW_LOOP_OUT="$TMP/out.json" REVIEW_LOOP_VERBOSE=0 bash "$LOOP" "$TMP/p"
  [ "$status" -eq 0 ]
  assert_output_matches "web-xp-approve-exclusions"
  run cat "$TMP/prompt"
  assert_output_matches "NOT approved"
  assert_output_matches "\+Deferred: filed as its own issue"
  assert_output_not_matches "maintainer has decided"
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
