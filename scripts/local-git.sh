#!/usr/bin/env bash
# Serve this repository to ArgoCD inside the kind docker network, read-only.
#
# Only what GitHub accepted is published: origin/main after `git fetch`, and
# only if that commit is signed by GitHub's web-flow key (squash merges made
# through a pull request are). A local commit, a local branch or an unsigned
# commit is never served, so the PR, CI and branch rules cannot be bypassed
# from this machine. ArgoCD checks the same signature again (AppProject
# sourceIntegrity, gitops/bootstrap/projects.yaml).
#
#   scripts/local-git.sh                    start the git daemon if needed, publish origin/main
#   scripts/local-git.sh sync               publish origin/main only
#   scripts/local-git.sh sync --allow-rollback
#                                           also publish when origin/main does not descend from
#                                           what is served now (logged; otherwise refused, so a
#                                           rollback cannot happen by accident)
#
# URL inside the cluster: git://k8s-practice-git/k8s-practice.git
# Every publish and refusal is appended to .local/git/publish.log.
set -euo pipefail
cd "$(dirname "$0")/.."
KEYFILE=$PWD/keys/github-web-flow.asc

# GitHub web-flow signing key, from https://github.com/web-flow.gpg (2026-12-13):
#   pub rsa4096 2024-01-16 B5690EEEBB952194  "GitHub <noreply@github.com>"
#   fingerprint 968479A1AFF927E37D1A566BB5690EEEBB952194
# The old key 4AEE18F83AFDEB23 (expired 2024-01-16) is left out on purpose.
WEB_FLOW_FPR=968479A1AFF927E37D1A566BB5690EEEBB952194

cmd=start allow_rollback=false
for a in "$@"; do
  case "$a" in
    sync) cmd=sync ;;
    --allow-rollback) allow_rollback=true ;;
    *) echo "usage: $0 [sync] [--allow-rollback]" >&2; exit 2 ;;
  esac
done

# One mirror per clone, kept in the main checkout: every git worktree of this
# repo publishes to the same place, the one the git daemon container mounts.
ROOT=$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")
NAME=k8s-practice-git
IMAGE=k8s-practice-git:local # local build (FROM below is pinned)
MIRROR=$ROOT/.local/git/k8s-practice.git
LOG=$ROOT/.local/git/publish.log
mkdir -p "$ROOT/.local/git"
[ -d "$MIRROR" ] || git init -q --bare "$MIRROR"

log() { printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" | tee -a "$LOG" >&2; }
refuse() { log "REFUSED: $*"; exit 1; }

# A keyring of its own holding only the pinned key: the user's keyring is
# neither read nor changed, and no other key can make a commit look valid.
export GNUPGHOME=$ROOT/.local/gnupg-web-flow
rm -rf "$GNUPGHOME"; mkdir -m 700 "$GNUPGHOME"
# only public keys here: a plain pubring file (empty common.conf: no
# keyboxd) and no gpg-agent, which verifying does not need
: > "$GNUPGHOME/common.conf"
echo no-autostart > "$GNUPGHOME/gpg.conf"
gpg --batch --quiet --import "$KEYFILE" 2>/dev/null || refuse "cannot import $KEYFILE"
have=$(gpg --batch --with-colons --fingerprint 2>/dev/null | awk -F: '$1=="fpr"{print $10}')
[ "$have" = "$WEB_FLOW_FPR" ] || refuse "keys/github-web-flow.asc holds '$have', expected $WEB_FLOW_FPR"

git fetch -q origin main
commit=$(git rev-parse --verify 'origin/main^{commit}')
short=$(git rev-parse --short "$commit")

# The signature must be good and made by the pinned key (VALIDSIG's last
# field is the primary key's fingerprint, also when a subkey signed).
status=$(git -c gpg.format=openpgp -c gpg.program=gpg verify-commit --raw "$commit" 2>&1) || true
if ! printf '%s\n' "$status" | grep -q '^\[GNUPG:\] GOODSIG ' ||
   ! printf '%s\n' "$status" | awk '$1=="[GNUPG:]" && $2=="VALIDSIG" {print $NF}' | grep -qx "$WEB_FLOW_FPR"; then
  refuse "origin/main $short is not signed by GitHub's web-flow key; nothing published"
fi

# Never move main backwards or sideways without saying so.
published=$(git --git-dir="$MIRROR" rev-parse -q --verify 'refs/heads/main^{commit}' || true)
force=()
if [ -n "$published" ] && [ "$published" != "$commit" ]; then
  git fetch -q "$MIRROR" main 2>/dev/null || true # the served commit may be missing from this clone
  if ! git merge-base --is-ancestor "$published" "$commit" 2>/dev/null; then
    $allow_rollback || refuse "origin/main $short does not descend from the served ${published:0:7}; nothing published (--allow-rollback replaces it)"
    log "ROLLBACK allowed by --allow-rollback: served $published replaced by $commit"
    force=(--force)
  fi
fi

if [ "$published" = "$commit" ]; then
  log "unchanged: origin/main $commit is already served"
else
  git push -q ${force[@]+"${force[@]}"} "$MIRROR" "$commit:refs/heads/main"
  log "published origin/main $commit (signed by web-flow $WEB_FLOW_FPR)"
fi

if [ "$cmd" = start ] && ! docker ps --format '{{.Names}}' | grep -qx "$NAME"; then
  # alpine packages git-daemon apart from git, and the public git images leave it out
  if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
    printf 'FROM alpine:3.22@sha256:49340b346798875b5592e5d420241f2f9cfba5f47e62ebb1446a1b34734e898f\nRUN apk add --no-cache git-daemon\n' | docker build -q -t "$IMAGE" - >/dev/null
  fi
  docker rm -f "$NAME" >/dev/null 2>&1 || true
  # safe.directory: the mounted repo is owned by the host user, not the
  # container's; -c settings are inherited by the upload-pack it spawns
  docker run -d --name "$NAME" --network kind --restart unless-stopped \
    -v "$ROOT/.local/git:/srv:ro" --entrypoint git "$IMAGE" \
    -c safe.directory='*' daemon --reuseaddr --export-all --base-path=/srv /srv >/dev/null
fi
echo "published origin/main @ $short to git://$NAME/k8s-practice.git"
