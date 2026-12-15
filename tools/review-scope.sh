#!/usr/bin/env bash
#
# review-scope.sh — decide which files the review looks at.
#
# Reads a NUL-delimited list of paths on stdin and writes, NUL-delimited to
# stdout, just the ones in scope. One place makes this decision so the change-set
# builder (review-diff.sh), the Stop hook's gate (review-stop-hook.sh), and the
# loop's touched-file list (code-loop.sh) can never disagree about scope.
#
# In scope: web front-end code. That is every .html and .css file, and the
# .js/.mjs/.ts files that run in the browser. A .js/.mjs/.ts file that is Node
# code — a command-line script or a server module — is out of scope: Node is a
# controlled environment this loop does not judge. The kind is read from the
# file's own content, not from its directory, so the decision does not depend on
# a "web/" folder existing or holding only web files.
#
# A .js/.mjs/.ts file counts as Node only on a strong, unambiguous marker:
#   - a "#!...node" shebang on the first line
#   - a CommonJS "require(" call or "module.exports"
#   - an import from a "node:" builtin
# Nothing weaker counts — a bare "process" or "fs" mention does not — so a file
# that is ambiguous is reviewed rather than wrongly skipped. A path with no file
# on disk (a deletion) cannot be read, so it keeps the extension-only decision.
#
# Out of scope: the .web-xp-drafts/ folder, which holds staged drafts.
#
# Out of scope: test code. It gets a separate review approach, so this loop does
# not judge it. A path is test code when it has a test directory anywhere in it
# (test*/, __tests__/, spec/, e2e/) or its file name is *.test.* or *.spec.* .
# Note: "test*/" also matches a directory like testimonials/; tighten this to
# test/ and tests/ if a project has app directories whose names start with
# "test".
#
set -uo pipefail
shopt -s nocasematch

# A .js/.mjs/.ts file that is Node code rather than browser code, decided from
# strong markers in the file itself. Returns 0 (is Node) only on a clear signal,
# so ambiguous browser code is kept in scope.
is_node_file() {
  local file="$1" first=''
  # A shebang naming node on the first line.
  IFS= read -r first < "$file" 2>/dev/null || first=''
  case "$first" in
    '#!'*node*) return 0 ;;
  esac
  # A node: builtin import, a CommonJS require( call, or module.exports. The
  # "require" match needs a non-word char (or start) before it so "acquire(" and
  # the like do not count; "node:" in quotes covers both import and require forms.
  grep -Eq "(^|[^[:alnum:]_])require[[:space:]]*\(|module\.exports|['\"]node:" "$file" 2>/dev/null
}

while IFS= read -r -d '' f; do
  # Web front-end extension, or drop it.
  case "$f" in
    *.js|*.mjs|*.ts|*.html|*.css) ;;
    *) continue ;;
  esac
  # Staged drafts and their review records (.web-xp-drafts/) are not app code.
  # The drafts are reviewed with code-loop.sh --drafts, under their target path.
  case "$f" in
    .web-xp-drafts/*) continue ;;
  esac
  # A test directory anywhere in the path. Lead with "/" so a top-level test
  # directory ("test/foo.js") matches the "*/dir/*" shapes too.
  case "/$f" in
    */test*/*|*/__tests__/*|*/spec/*|*/e2e/*) continue ;;
  esac
  # A test file name.
  case "$f" in
    *.test.*|*.spec.*) continue ;;
  esac
  # .html and .css are always browser code. A .js/.mjs/.ts file is dropped when
  # it is Node code. A missing file (a deletion) cannot be read, so it stays in
  # by extension.
  case "$f" in
    *.js|*.mjs|*.ts)
      if [ -f "$f" ] && is_node_file "$f"; then continue; fi
      ;;
  esac
  printf '%s\0' "$f"
done
