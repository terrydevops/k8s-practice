#!/usr/bin/env bash
# Serve this repository to ArgoCD inside the kind docker network, read-only.
# ArgoCD follows committed state on main, so commit first, then publish.
#
#   scripts/local-git.sh         start the git daemon if needed, publish main
#   scripts/local-git.sh sync    publish main only
#
# URL inside the cluster: git://k8s-practice-git/k8s-practice.git
set -euo pipefail
cd "$(dirname "$0")/.."
NAME=k8s-practice-git
IMAGE=k8s-practice-git:local # local build (FROM below is pinned)
MIRROR=.local/git/k8s-practice.git

[ -d "$MIRROR" ] || git init -q --bare "$MIRROR"
git push -q --force "$MIRROR" main:main

if [ "${1:-}" != sync ] && ! docker ps --format '{{.Names}}' | grep -qx "$NAME"; then
  # alpine packages git-daemon apart from git, and the public git images leave it out
  if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
    printf 'FROM alpine:3.22@sha256:49340b346798875b5592e5d420241f2f9cfba5f47e62ebb1446a1b34734e898f\nRUN apk add --no-cache git-daemon\n' | docker build -q -t "$IMAGE" - >/dev/null
  fi
  docker rm -f "$NAME" >/dev/null 2>&1 || true
  # safe.directory: the mounted repo is owned by the host user, not the
  # container's; -c settings are inherited by the upload-pack it spawns
  docker run -d --name "$NAME" --network kind --restart unless-stopped \
    -v "$PWD/.local/git:/srv:ro" --entrypoint git "$IMAGE" \
    -c safe.directory='*' daemon --reuseaddr --export-all --base-path=/srv /srv >/dev/null
fi
echo "published main @ $(git rev-parse --short main) to git://$NAME/k8s-practice.git"
