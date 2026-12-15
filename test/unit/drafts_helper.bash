# Shared setup for the staged-drafts tests: draft-hook.bats, drafts-review.bats,
# bash-check.bats, and drafts-wiring.bats.

load 'test_helper'

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  HOOK="$REPO_ROOT/tools/review-draft-hook.sh"
  LOOP="$REPO_ROOT/tools/code-loop.sh"
  BASH_HOOK="$REPO_ROOT/tools/review-bash-hook.sh"
  STOP_HOOK="$REPO_ROOT/tools/review-stop-hook.sh"
  # Resolve symlinks (macOS /var -> /private/var) so paths match what git prints.
  TMP="$(cd "$(mktemp -d)" && pwd -P)"
  export WEB_XP_STATE_DIR="$TMP/state"
  # A HOME with the installed standard, which the hooks check for.
  export HOME="$TMP/home"
  mkdir -p "$HOME/.web-xp"
  : > "$HOME/.web-xp/code-guidelines.md"
  make_codex_stub
  P="$TMP/p"
  make_repo "$P"
}

teardown() { rm -rf "$TMP"; }

git_t() { git -c user.email=t@t -c user.name=t "$@"; }

# A repo on a task branch with one CSS file, one JS file, a contract file, and a
# .gitignore that ignores the review's working files.
make_repo() {
  local d="$1"
  mkdir -p "$d/css" "$d/js"
  git -C "$d" init -q
  git -C "$d" symbolic-ref HEAD refs/heads/main
  : > "$d/CLAUDE.md"
  printf '.price {\n  color: red;\n}\n' > "$d/css/a.css"
  printf 'const a = 1;\n' > "$d/js/a.js"
  printf '.web-xp-drafts/\n.web-xp-review-responses.md\n' > "$d/.gitignore"
  git_t -C "$d" add -A
  git_t -C "$d" commit -qm base
  git -C "$d" checkout -qb feat
}

# A stub codex. Each run appends its prompt to $TMP/prompts and a line to
# $TMP/codex.calls. The general pass writes $FINDINGS (default []); the other
# passes write []. With $MUTATE set to a file, the general pass appends to it,
# acting as a reviewer that changes a draft. With $CODEX_FAIL=1 it exits 1.
make_codex_stub() {
  mkdir -p "$TMP/bin"
  cat > "$TMP/bin/codex" <<'EOF'
#!/usr/bin/env bash
prompt="${@: -1}"
[ "${CODEX_FAIL:-0}" = "1" ] && exit 1
printf '%s\n---\n' "$prompt" >> "$TMP_DIR/prompts"
echo call >> "$TMP_DIR/codex.calls"
f="$(printf '%s' "$prompt" | grep -oE 'JSON array to [^ ]+' | head -1 | sed 's/^JSON array to //; s/[.;,]$//')"
case "$prompt" in
  *"The change under review"*)
    printf '%s\n' "${FINDINGS:-[]}" > "$f"
    if [ -n "${MUTATE:-}" ]; then
      printf 'changed\n' >> "$MUTATE"
    fi
    ;;
  *) echo '[]' > "$f" ;;
esac
exit 0
EOF
  chmod +x "$TMP/bin/codex"
}

# Run the staging hook with a tool call built by jq.
#   $1 tool name, $2 jq expression for tool_input
stage() {
  local input
  input="$(jq -cn --arg t "$1" "{session_id: \"s1\", tool_name: \$t, tool_input: ($2)}")"
  run env PATH="$TMP/bin:$PATH" bash "$HOOK" <<< "$input"
}

# Stage an Edit of a file in the repo.
#   $1 path in the repo, $2 old_string, $3 new_string
stage_edit() {
  stage Edit "{file_path: \"$P/$1\", old_string: \"$2\", new_string: \"$3\"}"
}

# Run code-loop.sh --drafts on the repo. Arguments are extra environment
# settings, such as FINDINGS=...
review() {
  run env PATH="$TMP/bin:$PATH" TMP_DIR="$TMP" WEB_XP_CG="$HOME/.web-xp/code-guidelines.md" \
    REVIEW_LOOP_OUT="$TMP/out.json" "$@" bash "$LOOP" --drafts "$P"
}

# The path of one of the repo's review state files in the state dir.
state_file() {
  printf '%s/%s.%s' "$WEB_XP_STATE_DIR" "$(printf '%s' "$P" | tr '/' '%')" "$1"
}

# The number of Codex runs so far.
codex_calls() {
  if [ -f "$TMP/codex.calls" ]; then
    wc -l < "$TMP/codex.calls" | tr -d ' '
  else
    echo 0
  fi
}

# A finding Claude can fix.
FINDING='[{"file":"css/a.css","line":2,"rule":"Colors","problem":"blue is hardcoded","fix":"use a token","trigger":""}]'
# Another finding Claude can fix, with a different rule.
OTHER_FINDING='[{"file":"css/a.css","line":1,"rule":"Naming","problem":"price is vague","fix":"name it product-price","trigger":""}]'
# A dispute Codex could not refute, and a user decision.
MIXED_FINDINGS='[{"file":"css/a.css","line":2,"rule":"Colors","problem":"blue is hardcoded","fix":"use a token","trigger":"","dispute":"unrefuted"},{"file":"js/a.js","line":1,"rule":"Intent","problem":"two carts","fix":"ask","trigger":"a buyer opens two carts"}]'
