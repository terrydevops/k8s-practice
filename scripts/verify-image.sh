#!/usr/bin/env bash
# Verify one of our images before it is used: signed keyless by this repo's
# release workflow, on a vX.Y.Z tag, and carrying a signed CycloneDX SBOM.
#
#   scripts/verify-image.sh ghcr.io/terrydevops/<name>@sha256:<digest> [...]
#
# What must match (Fulcio certificate in the signature, checked against the
# Rekor transparency log):
#   identity  https://github.com/terrydevops/k8s-practice/.github/workflows/release.yml@refs/tags/vX.Y.Z
#   issuer    https://token.actions.githubusercontent.com (GitHub Actions OIDC)
#   also      workflow repository terrydevops/k8s-practice, trigger push
# A signature from any other repo, workflow, branch or issuer fails, and so
# does an image named by tag: a tag can be moved, the digest is what is signed.
#
# cosign runs as its image pinned by digest (same pin as release.yml). Needs
# network (registry, Rekor, Sigstore's TUF root). The packages must be public,
# or DOCKER_CONFIG must point at a config with plain credentials for ghcr.io.
set -euo pipefail

COSIGN=ghcr.io/sigstore/cosign/cosign:v3.1.6@sha256:7d08ec40d6f6fd9ced81a498c367ee6d4dd90d73218f58a791f78661bdbef769 # .tool-versions

REPO=terrydevops/k8s-practice
IDENTITY="^https://github\.com/${REPO//./\\.}/\.github/workflows/release\.yml@refs/tags/v[0-9]+\.[0-9]+\.[0-9]+\$"
ISSUER=https://token.actions.githubusercontent.com

[ $# -gt 0 ] || { echo "usage: $0 <image>@sha256:<digest>..." >&2; exit 2; }

auth=()
[ -n "${DOCKER_CONFIG:-}" ] && auth=(-e DOCKER_CONFIG=/docker-config -v "$DOCKER_CONFIG:/docker-config:ro")
cosign() { docker run --rm ${auth[@]+"${auth[@]}"} "$COSIGN" "$@"; }

who=(--certificate-identity-regexp "$IDENTITY" --certificate-oidc-issuer "$ISSUER"
  --certificate-github-workflow-repository "$REPO" --certificate-github-workflow-trigger push)

failed=""
for ref in "$@"; do
  # by digest only; which registry is allowed is the admission policy's job
  # (image-digest), the signer's identity is this script's
  if ! [[ $ref =~ ^[a-z0-9.-]+(:[0-9]+)?/[a-z0-9._/-]+@sha256:[0-9a-f]{64}$ ]]; then
    echo "FAIL $ref: not <registry>/<name>@sha256:<digest>"; failed="$failed $ref"; continue
  fi
  echo "== $ref"
  if cosign verify "${who[@]}" "$ref" >/dev/null &&
     cosign verify-attestation --type cyclonedx "${who[@]}" "$ref" >/dev/null; then
    echo "ok   $ref: signature and CycloneDX attestation from $REPO release.yml on a v* tag"
  else
    echo "FAIL $ref"; failed="$failed $ref"
  fi
done

if [ -n "$failed" ]; then echo "FAILED:$failed"; exit 1; fi
