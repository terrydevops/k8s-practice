# rpc-health-sidecar: haproxy agent-check: weights geth by its lag behind besu
#
# Built by .github/workflows/release.yml with the build context
# gitops/apps/ethereum/base/rpc (the script stays next to the
# manifests that still mount it from a ConfigMap, so there is one copy).
# Locally: docker buildx build -f images/rpc-health-sidecar/Dockerfile gitops/apps/ethereum/base/rpc
#
# Base pinned by tag and index digest (multi-arch); the same node version the
# manifests run today. Dependabot (docker, 7-day cooldown) bumps both.
FROM node:26.14.0-alpine@sha256:454d0b047f8c94058fee4e5c4c05c6ff84eb61989321c334cbb6f343f295a9eb

# The node 26.8.1-alpine image was built 2026-08-27; its Alpine packages have
# fixed HIGH CVEs (busybox, openssl, musl, zlib in 2026-12): upgraded at
# build time from Alpine's signed repository (apk checks the signatures with
# the keys in the base image); the SBOM records what was installed. Moving
# node to a current patch release would make this a no-op.
# Our scripts import only node: built-ins (scripts/deps.sh), so the package
# managers the base image ships are not needed: removed, less to scan and
# nothing that can fetch code at run time.
RUN apk upgrade --no-cache \
 && rm -rf /usr/local/lib/node_modules /usr/local/bin/npm /usr/local/bin/npx \
      /usr/local/bin/corepack /usr/local/bin/yarn /usr/local/bin/yarnpkg /opt/yarn-*

# Owned by root and read-only: the process (uid 1000) cannot change its own
# code, and nothing is written at run time, so readOnlyRootFilesystem works.
# (WORKDIR first: a directory COPY creates would get the file's 0444.)
WORKDIR /app
COPY --chown=0:0 --chmod=0444 health-sidecar.mjs /app/health-sidecar.mjs

# numeric, so the kubelet can check runAsNonRoot without the passwd file
USER 1000:1000
EXPOSE 9999 9998
ENTRYPOINT ["node", "/app/health-sidecar.mjs"]
