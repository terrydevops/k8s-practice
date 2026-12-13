#!/usr/bin/env bash
# Offline checks for gitops/, adapted from gke-practice .github/workflows/gitops.yml.
# Every tool runs in a pinned container: nothing to install, and CI can run the
# same script. No cluster access.
#
#  1. Render every kustomize directory and check each object with
#     kubeconform -strict (unknown fields fail): Kubernetes schemas for built-in
#     kinds, the datreeio CRDs-catalog (pinned commit) for ArgoCD, Prometheus
#     operator and other CRDs. Plain manifest directories are checked as they are.
#  2. Extract every PrometheusRule into a rule file, let promtool parse it
#     (kubeconform only sees a string), then run the unit tests in tests/rules.
#
# Not checked: Helm chart contents (ArgoCD renders those in the cluster).
set -euo pipefail
cd "$(dirname "$0")/.."

K8S_VERSION=1.35.0   # the kind cluster
# images as name:tag@sha256:<digest>: the tag for readers, the digest is what
# runs (scripts/deps.sh fails on a tag alone). Dependabot does not read shell
# scripts; to update, resolve the new tag with
# `docker buildx imagetools inspect <name:tag>` and change both.
KUBECONFORM=ghcr.io/yannh/kubeconform:v0.8.0@sha256:faffaf43f95aa6425306e1ab8d6fcad72acb9049158f38e574c085ea1ec0f64e
PROMTOOL=prom/prometheus:v3.14.0@sha256:5ce7540c3c00ef4ab0c9d2c995c6a5b9c421f44b4a115d97a2c7af3b1c21cbb0
PYTHON=python:3.13.13-alpine3.22@sha256:e81548ac35b07a3bd4805f275107592ef458b1e893c0e04d45aedaa19416cca5
CRDS_CATALOG=https://raw.githubusercontent.com/datreeio/CRDs-catalog/6e340600b8bfce7a453522e14b4d10f3c74cdc16

# under the repo, not /var/folders: colima shares only the home directory with
# its VM, and a system temp dir is mounted into the tool containers empty
mkdir -p .local
work=$(mktemp -d "$PWD/.local/check.XXXXXX")
trap 'rm -rf "$work"' EXIT
failed=""

kc() { # file-or-dir: kubeconform, input mounted read-only under /in
  # a file keeps a .yaml name: kubeconform skips anything else, and then
  # reports "0 resources" as a pass. An empty check fails here instead.
  local target=/in/x
  [ -f "$1" ] && target=/in/x.yaml
  local out
  out=$(docker run --rm -v "$1:$target:ro" "$KUBECONFORM" -strict -summary \
    -skip CustomResourceDefinition -kubernetes-version "$K8S_VERSION" \
    -schema-location default \
    -schema-location "$CRDS_CATALOG/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json" \
    "$target") || { echo "$out"; return 1; }
  echo "$out"
  if echo "$out" | grep -q "Summary: 0 resource"; then echo "nothing was checked"; return 1; fi
}

echo "## 1. render and schema check"
all="$work/all.yaml"
: > "$all"
for k in $(find gitops -name kustomization.yaml | sort); do
  d=$(dirname "$k")
  out="$work/$(echo "$d" | tr / _).yaml"
  echo "== $d"
  # built to a file first: a failed build piped on would look like an empty, valid stream
  if kubectl kustomize "$d" > "$out" && kc "$out"; then
    cat "$out" >> "$all"; echo "---" >> "$all"
  else
    failed="$failed $d"
  fi
done
# directories ArgoCD reads as plain manifests (no kustomization.yaml)
for d in gitops/bootstrap gitops/addons; do
  echo "== $d (plain manifests)"
  kc "$PWD/$d" || failed="$failed $d"
done

echo "## 2. alert rules"
mkdir -p "$work/rules"
docker run --rm -i -v "$PWD/scripts:/s:ro" -v "$work/rules:/out" "$PYTHON" \
  sh -c 'pip install -q --disable-pip-version-check --root-user-action=ignore pyyaml==6.0.2 && python3 /s/extract-rules.py /out' < "$all"
cp tests/rules/*.test.yaml "$work/rules/"
docker run --rm -v "$work/rules:/r" -w /r --entrypoint sh "$PROMTOOL" \
  -c 'promtool check rules $(ls *.yaml | grep -v "\.test\.yaml$") && promtool test rules *.test.yaml' \
  || failed="$failed rules"

if [ -n "$failed" ]; then echo "FAILED:$failed"; exit 1; fi
echo "all checks passed"
