#!/usr/bin/env bash
# gitleaks over git history, with the repo's .gitleaks.toml; findings redacted.
#   scripts/gitleaks.sh                 every commit
#   scripts/gitleaks.sh BASE..HEAD      only those commits (CI: the PR's)
#
# Runs the gitleaks image pinned by digest (the same one .githooks/pre-commit
# uses). It replaced gitleaks/gitleaks-action, which downloads the release
# tarball at run time with @actions/tool-cache and checks no checksum, and
# caches the binary in the Actions cache.
set -euo pipefail
cd "$(dirname "$0")/.."

GITLEAKS=ghcr.io/gitleaks/gitleaks:v8.30.1@sha256:c00b6bd0aeb3071cbcb79009cb16a60dd9e0a7c60e2be9ab65d25e6bc8abbb7f # .tool-versions

args=(git --config /repo/.gitleaks.toml --redact --no-banner --exit-code 1)
if [ -n "${1:-}" ]; then args+=("--log-opts=--no-merges $1"); fi
# in a git worktree .git is a file pointing into the main repo's .git: mount
# that too (read-only, same path), or gitleaks sees no history
mounts=(-v "$PWD:/repo:ro")
common=$(cd "$(git rev-parse --git-common-dir)" && pwd)
[ "$common" = "$PWD/.git" ] || mounts+=(-v "$common:$common:ro")
# the mounted repo is owned by another uid than the container's: tell git it is safe.
# gitleaks logs a git error and still exits 0 having scanned nothing, so its
# log is checked too.
out=$(docker run --rm "${mounts[@]}" \
  -e GIT_CONFIG_COUNT=1 -e GIT_CONFIG_KEY_0=safe.directory -e GIT_CONFIG_VALUE_0='*' \
  "$GITLEAKS" "${args[@]}" /repo 2>&1) && rc=0 || rc=$?
echo "$out"
if [ "$rc" -eq 0 ] && grep -q ' ERR ' <<<"$(sed 's/\x1b\[[0-9;]*m//g' <<<"$out")"; then
  echo "gitleaks reported an error; failing" >&2; exit 1
fi
exit "$rc"
