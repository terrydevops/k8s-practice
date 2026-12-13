#!/usr/bin/env bash
# CI/CD checks: the GitHub Actions workflows themselves are code that runs with
# a token, so they are linted like code.
#
#  1. zizmor (security audit: dangerous triggers, template injection, unpinned
#     actions, credential persistence, excessive permissions, Dependabot
#     cooldown, ...) over .github/workflows and .github/dependabot.yml, and
#     actionlint (syntax, expressions, shellcheck on run: blocks) over the
#     workflows. Any finding fails. Config: .github/zizmor.yml
#     (every action must be pinned to a commit SHA, GitHub's own included).
#  2. Negative fixtures in tests/workflows (outside .github/workflows, so they
#     never run): each must fail the gate, and each "# expect: <tool>: <text>"
#     line in it must appear in that tool's output. Proves the gate fails on
#     the attacks it is meant to catch, not only that it runs.
#
# Both tools run in containers pinned by digest. With GH_TOKEN set, zizmor
# also runs its online audits (impostor commits, known-vulnerable actions,
# ref confusion) on step 1; without it, offline. Fixtures always run offline:
# their SHAs are made up.
set -euo pipefail
cd "$(dirname "$0")/.."

ZIZMOR=ghcr.io/zizmorcore/zizmor@sha256:ecd3ffe6158de1322e05a044ed43749bee12b1dccb7e1a7859bc6ac4b2a1c516 # 1.33.1
ACTIONLINT=rhysd/actionlint@sha256:b1934ee5f1c509618f2508e6eb47ee0d3520686341fec936f3b79331f9315667 # 1.7.12

zizmor() { # [--offline] paths...
  local token=()
  [ -n "${GH_TOKEN:-}" ] && token=(-e GH_TOKEN)
  docker run --rm ${token[@]+"${token[@]}"} -v "$PWD:/repo:ro" -w /repo "$ZIZMOR" \
    --no-progress --config .github/zizmor.yml "$@"
}
actionlint() { docker run --rm -v "$PWD:/repo:ro" -w /repo "$ACTIONLINT" -no-color "$@"; }

failed=""

echo "## 1. .github (workflows, dependabot.yml)"
online=(); [ -n "${GH_TOKEN:-}" ] || online=(--offline)
echo "== zizmor ${online[*]:-(online audits on)}"
zizmor ${online[@]+"${online[@]}"} .github/workflows .github/dependabot.yml || failed="$failed zizmor"
echo "== actionlint"
if actionlint .github/workflows/*.yml; then echo "no findings"; else failed="$failed actionlint"; fi

echo "## 2. negative fixtures fail the gate"
for f in tests/workflows/*.yml tests/workflows/*/dependabot.yml; do
  z=$(zizmor --offline "$f" 2>&1) && zrc=0 || zrc=$?
  # a Dependabot config is not a workflow: zizmor only
  if [ "$(basename "$f")" = dependabot.yml ]; then a="(not a workflow)"; arc=0
  else a=$(actionlint "$f" 2>&1) && arc=0 || arc=$?; fi
  ok=1
  if [ "$zrc" -eq 0 ] && [ "$arc" -eq 0 ]; then ok=0; echo "FAIL $f: passed both tools"; fi
  while IFS= read -r line; do
    tool=${line%%:*}; text=${line#*: }
    case $tool in
      zizmor) out=$z ;; actionlint) out=$a ;; *) echo "FAIL $f: unknown tool in '$line'"; ok=0; continue ;;
    esac
    if ! grep -qF -- "$text" <<<"$out"; then ok=0; echo "FAIL $f: $tool did not report '$text'"; fi
  done < <(sed -n 's/^# expect: //p' "$f")
  if [ -z "$(sed -n 's/^# expect: //p' "$f")" ]; then ok=0; echo "FAIL $f: no '# expect:' line"; fi
  if [ "$ok" -eq 1 ]; then
    echo "ok   $f (zizmor exit $zrc, actionlint exit $arc): $(sed -n 's/^# expect: //p' "$f" | paste -sd ';' -)"
  else
    printf '%s\n' "$z" "$a" | sed 's/^/    /'; failed="$failed $f"
  fi
done

if [ -n "$failed" ]; then echo "FAILED:$failed"; exit 1; fi
echo "all workflow checks passed"
