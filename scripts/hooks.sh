#!/usr/bin/env bash
# Enables the repo's git hooks (.githooks/pre-commit: gitleaks on staged changes).
set -euo pipefail
cd "$(dirname "$0")/.."
git config core.hooksPath .githooks
echo "core.hooksPath = $(git config core.hooksPath)"
