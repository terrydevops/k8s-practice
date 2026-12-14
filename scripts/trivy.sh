#!/usr/bin/env bash
# Trivy fs over the repo: dependencies, secrets and misconfiguration, HIGH and
# CRITICAL, fixed issues only; any finding fails. Accepted findings go in
# .trivyignore.yaml, one entry per file with its reason. policy/tests is
# skipped: its fixtures break the rules on purpose (gitleaks still scans them).
# Terraform working files are skipped too: they are gitignored, so CI never
# sees them, but a local run would (kind's tfstate holds the cluster's keys,
# .terraform holds downloaded modules). The scan should match CI's checkout.
# A tfstate committed by mistake is still caught by gitleaks on the PR.
#
# Runs the Trivy image pinned by digest. It replaced aquasecurity/trivy-action,
# whose setup-trivy step runs contrib/install.sh from the trivy repo: that
# script checks the tarball against the checksums file downloaded from the
# same release, so it catches a corrupt download but not a swapped release,
# and nothing is pinned on our side. The vulnerability database is still
# downloaded at run time (data, not code), into .local/ (not in git).
set -euo pipefail
cd "$(dirname "$0")/.."

TRIVY=ghcr.io/aquasecurity/trivy:0.76.2@sha256:8f6bb947dbc528902e11f2f5be52f7b519f6a39d5d148f41166f2040499768fb # .tool-versions

mkdir -p .local/trivy-cache
docker run --rm -v "$PWD:/repo:ro" -v "$PWD/.local/trivy-cache:/cache" -w /repo \
  "$TRIVY" fs --cache-dir /cache \
  --scanners vuln,secret,misconfig --severity CRITICAL,HIGH --ignore-unfixed \
  --ignorefile .trivyignore.yaml --skip-dirs policy/tests --skip-dirs .local \
  --skip-dirs '**/.terraform' --skip-files '**/terraform.tfstate' --skip-files '**/terraform.tfstate.*' \
  --exit-code 1 .
