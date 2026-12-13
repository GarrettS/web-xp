#!/usr/bin/env bash
# Rebuilds generated adapter output from shared sources: the adapter skills
# (from adapters/shared-base/skills/) and the contract templates
# CLAUDE.example.md and CODEX.example.md (from adapters/shared-base/AGENT.md).
# Run before committing any change under adapters/shared-base/.
#
# It does NOT assemble .claude/skills/ in the repo — that directory is
# gitignored and populated by bin/install.sh at install time.

set -euo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel)"

bash "$REPO_ROOT/tools/build-adapter-skills.sh"
bash "$REPO_ROOT/tools/build-contracts.sh"

echo "check-web-xp-sync: adapter skills and contract templates rebuilt from shared sources."
