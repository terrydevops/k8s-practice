#!/usr/bin/env bash
# Policy checks: the Gatekeeper ConstraintTemplates and Constraints in policy/,
# run with gator, Gatekeeper's CLI. The same files are meant to be synced into
# the cluster later (docs/plans/supply-chain-plan.md, phase 4), so CI and
# admission run one copy of each rule.
#
#  1. gator verify: every Suite in policy/tests (each rule has passing and
#     failing fixtures, with the expected messages).
#  2. Negative fixtures through the gate itself: every disallowed-*.yaml of a
#     deny constraint must make `gator test --deny-only` exit non-zero, and of
#     a warn constraint must not. Proves the gate fails when it should, not
#     only that the Rego returns something.
#  3. gator test on the rendered manifests of every app overlay, placed in
#     the namespace ArgoCD deploys it to (<app>-<env>-app, see
#     gitops/bootstrap/applicationsets.yaml). Deny violations fail; warnings
#     are printed and do not.
#  4. gator test on the ArgoCD objects (gitops/bootstrap, gitops/addons, and the
#     root Application and its AppProject rendered from modules/gitops-bootstrap):
#     where ArgoCD may pull from, and that every project verifies commit
#     signatures of this repo (argocd-sources). Deny violations fail.
#
# gator is a pinned release binary, checked against the release's sha256 before
# use, kept in .local/ (not in git). Needs kubectl (kustomize) and curl.
set -euo pipefail
cd "$(dirname "$0")/.."

GATOR_VERSION=v3.24.0 # keep in step with .tool-versions and, later, the Gatekeeper chart
case "$(uname -s)-$(uname -m)" in
  Linux-x86_64)  platform=linux-amd64  sha=64d7400649d2d48bcd31943ac9d050cdefd83eb128dadbe76e9595e9eada18f9 ;;
  Linux-aarch64) platform=linux-arm64  sha=028127791093cc8d9b1bb70fd36f9fc4a410805a5dcd16f92c265dedbcc4b22a ;;
  Darwin-arm64)  platform=darwin-arm64 sha=eae101c37c73a9dedaed226c64b268a95616709db2110165197dd14087f99371 ;;
  Darwin-x86_64) platform=darwin-amd64 sha=9834d44e3a14b5bc6c73233880eeae4440de90b2708e7cd0ef4fdf862ee9cd7e ;;
  *) echo "no pinned gator build for $(uname -s)-$(uname -m)" >&2; exit 1 ;;
esac

sha256() { if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1; }

gator_dir=.local/tools/gator-$GATOR_VERSION
gator=$gator_dir/gator
if [ ! -x "$gator" ]; then
  mkdir -p "$gator_dir"
  tarball=$gator_dir/gator.tar.gz
  curl -sSfL -o "$tarball" \
    "https://github.com/open-policy-agent/gatekeeper/releases/download/$GATOR_VERSION/gator-$GATOR_VERSION-$platform.tar.gz"
  if [ "$(sha256 "$tarball")" != "$sha" ]; then
    echo "gator $GATOR_VERSION $platform: checksum mismatch" >&2; rm -f "$tarball"; exit 1
  fi
  tar -xzf "$tarball" -C "$gator_dir" gator
  rm -f "$tarball"
fi
"$gator" --version

mkdir -p .local
work=$(mktemp -d "$PWD/.local/policy.XXXXXX")
trap 'rm -rf "$work"' EXIT
failed=""

echo "## 1. gator verify (policy/tests)"
"$gator" verify policy/tests/... || failed="$failed verify"

echo "## 2. negative fixtures fail the gate"
for c in policy/constraints/*.yaml; do
  name=$(basename "$c" .yaml)
  action=$(sed -n 's/^ *enforcementAction: *//p' "$c")
  fixtures=$(find "policy/tests/$name" -name 'disallowed*.yaml' 2>/dev/null | sort)
  if [ -z "$fixtures" ]; then echo "$name: no disallowed fixture"; failed="$failed $name"; continue; fi
  for f in $fixtures; do
    if "$gator" test --deny-only -f policy/templates -f "$c" -f "$f" </dev/null >/dev/null 2>&1; then rc=0; else rc=$?; fi
    if { [ "$action" = deny ] && [ "$rc" -ne 0 ]; } || { [ "$action" = warn ] && [ "$rc" -eq 0 ]; }; then
      echo "ok   $name ($action): $(basename "$f") exit $rc"
    else
      echo "FAIL $name ($action): $(basename "$f") exit $rc"; failed="$failed $name"
    fi
  done
done

echo "## 3. rendered overlays"
for o in $(find gitops/apps -path '*/overlays/*' -name kustomization.yaml | sort); do
  dir=$(dirname "$o")
  app=$(echo "$dir" | cut -d/ -f3); env=$(basename "$dir")
  ns="$app-$env-app"
  echo "== $dir -> namespace $ns"
  k="$work/$app-$env"
  mkdir -p "$k"
  # a kustomization around the overlay that only sets the namespace, as ArgoCD's destination does
  printf 'namespace: %s\nresources:\n  - %s\n' "$ns" "$(python3 -c 'import os,sys; print(os.path.relpath(sys.argv[1], sys.argv[2]))' "$PWD/$dir" "$k")" > "$k/kustomization.yaml"
  # rendered to a file first: a failed build piped on would look like an empty, valid stream
  if ! kubectl kustomize "$k" > "$k/rendered.yaml"; then failed="$failed $dir"; continue; fi
  gt() { "$gator" test "$@" -f policy/templates -f policy/constraints -f "$k/rendered.yaml" </dev/null; }
  # gator marks no line as a warning: the warnings are what --deny-only leaves out
  gt > "$k/all.txt" 2>&1 || true
  if gt --deny-only > "$k/deny.txt" 2>&1; then rc=0; else rc=$?; fi
  echo "warn (does not fail):"
  comm -23 <(sort "$k/all.txt") <(sort "$k/deny.txt") | sed 's/^/  /'
  echo "deny:"
  sed 's/^/  /' "$k/deny.txt"
  [ "$rc" -eq 0 ] || failed="$failed $dir"
done

echo "## 4. ArgoCD objects (gitops/bootstrap, gitops/addons, the root app and project)"
# plain manifests in the argocd namespace, plus the root Application that
# Terraform renders from modules/gitops-bootstrap, with the values envs/local/gitops passes
a="$work/argocd.yaml"
for f in gitops/bootstrap/*.yaml gitops/addons/*.yaml; do cat "$f"; echo "---"; done > "$a"
repo_url=$(sed -n 's/^ *repo_url *= *"\(.*\)"/\1/p' envs/local/gitops/main.tf)
revision=$(sed -n 's/^ *revision *= *"\(.*\)"/\1/p' envs/local/gitops/main.tf)
if [ -z "$repo_url" ] || [ -z "$revision" ]; then
  echo "repo_url / revision not found in envs/local/gitops/main.tf"; failed="$failed root-app"
fi
sed -e "s|\${repo_url}|$repo_url|" -e "s|\${revision}|$revision|" modules/gitops-bootstrap/bootstrap-app.yaml.tftpl >> "$a"
# the root app's project, as the module renders it: keys from signing_keys,
# mode from the require_signed_commits default
key_ids=$(sed -n 's/^ *\([0-9A-F]\{16\}\) *= *file(.*/"\1"/p' envs/local/gitops/main.tf | paste -sd, -)
required=$(awk '/^variable "require_signed_commits"/{v=1} v&&/default/{print $3; exit}' envs/local/gitops/main.tf)
if [ -z "$key_ids" ] || [ -z "$required" ]; then
  echo "signing_keys / require_signed_commits not found in envs/local/gitops/main.tf"; failed="$failed root-project"
fi
mode=none; [ "$required" = true ] && mode=head
echo "---" >> "$a"
sed -e "s|\${repo_url}|$repo_url|" -e "s|\${gpg_mode}|$mode|" -e "s|\${key_ids}|[$key_ids]|" \
  modules/gitops-bootstrap/bootstrap-project.yaml.tftpl >> "$a"
echo "$(grep -c '^kind: \(Application\|ApplicationSet\|AppProject\)$' "$a") ArgoCD objects"
if "$gator" test --deny-only -f policy/templates -f policy/constraints -f "$a" </dev/null > "$work/argocd.txt" 2>&1; then rc=0; else rc=$?; fi
sed 's/^/  /' "$work/argocd.txt"
[ "$rc" -eq 0 ] || failed="$failed argocd"

if [ -n "$failed" ]; then echo "FAILED:$failed"; exit 1; fi
echo "all policy checks passed"
