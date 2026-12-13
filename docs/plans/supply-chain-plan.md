# Plan: supply-chain security for the devnet platform (drafted 2026-12-13)

Status: **phase 1 built 2026-12-13** (see its status block below), plus the dependency and
CI/CD checks (section below); **deploy path closed** (section below; ArgoCD's half goes live
once `main` is GitHub-signed); **phase 2 built, not yet released**; phases 3-5 not started.
Reference implementation to borrow from:
`~/Documents/code/trust-wallet/lab/wallet-k8s-practice` (ci.yml, release.yml; its admission uses
Kyverno, this plan uses OPA / Gatekeeper).

## Goal

Only code we have vetted runs in the cluster, and we can prove it:

- every image is pinned by digest, comes from our own registry, and carries a signature from our
  CI identity;
- the code we write ourselves is built, scanned and signed like any other image;
- third-party images are taken in deliberately (verified, scanned, SBOM, approved), not pulled by tag;
- a change reaches an environment only through a reviewed pull request.

Why it matters here: Web3Signer holds the validator keys. A swapped Web3Signer or validator-client
image can steal keys or sign slashable messages. Image integrity is key custody.

## Where we are today

- **No CI** (`.github/workflows/` does not exist).
- **All images are third-party and pinned by tag, not digest:** besu, teku, web3signer, geth
  (client-go), lighthouse, prysm validator, haproxy, flyway, busybox, node.
- **Our own code runs from ConfigMaps on a stock `node:alpine` image:**
  `duty/duty-exporter.mjs`, `rpc/prober.mjs`, `rpc/health-sidecar.mjs`.
  This is a gap that signing alone would not close: an admission check on the image would only
  prove `node` is genuine, not that the mounted script is ours. Anyone who can edit the ConfigMap
  runs arbitrary code.
- No admission policy in the cluster.

## Trust model: two layers for third-party images

| Layer | Question it answers | Who signs | Checked where |
|---|---|---|---|
| 1. Upstream authenticity | Is this really the vendor's image, unmodified? | The vendor (if they sign) | Intake pipeline (CI) |
| 2. Our approval | Have we vetted and approved this digest? | Our CI (GitHub OIDC, keyless) | Cluster admission (Gatekeeper + Ratify) |

- Layer 1 per upstream, best available: verify a cosign signature with a **locked identity**
  (repo + workflow + ref, issuer `token.actions.githubusercontent.com`); else compare the digest
  with the vendor's published release checksums / signed release notes; else record that the image
  is only pinned and pulled from the official registry (weakest case, accepted knowingly).
  Check each project's own docs; do not assume a vendor signs.
- Layer 2 is one identity for everything, so the cluster policy stays simple. The layer-1 result
  is attached as an attestation.
- Our own images built `FROM` a third-party base: the base is pinned by digest in the Dockerfile
  and verified at build (layer 1); the final image is signed by us (layer 2). The final digest
  covers the base layers, so the base cannot be swapped afterwards; whether the base content is
  good still rests on layer 1.

Limits, stated plainly: a signature proves identity and integrity, not that upstream was not
compromised (tj-actions, xz-utils, SolarWinds all carried valid signatures or tags). Mitigations:
digest pinning with no auto-upgrade, a cooldown before adopting a new upstream release, checking
provenance against the source commit, Trivy, the public Rekor log, and the default-deny egress
that already limits what a bad image could send out.

## Phases

### 1. CI baseline (1-2 h)

- `.github/workflows/ci.yml`, top-level `permissions: {}`, per-job grants only.
- Every action pinned to a full commit SHA (comment with the version).
- gitleaks on the PR's commits; `.gitleaks.toml`; `make hooks` + pre-commit hook locally.
- Trivy `fs` scan: `vuln,secret,misconfig`, CRITICAL/HIGH, `ignore-unfixed`, fail the job.
- Existing checks moved into CI: `scripts/check.sh`, kustomize build + kubeconform, rule tests.
- **Policy engine: OPA (decided 2026-12-13).** One language (Rego) for Kubernetes and Terraform.
  One copy of each Kubernetes policy, run in two places:
  - CI: `gator test` / `gator verify` (Gatekeeper's CLI) evaluates the **same ConstraintTemplates
    and Constraints** that the cluster runs (phase 4) against `kustomize build` output of every
    overlay. No separate conftest copy of the Kubernetes rules, so CI and admission cannot drift.
    Pin gator to the Gatekeeper version in the cluster.
  - Terraform: `conftest` on `terraform show -json` plans (Gatekeeper does not see Terraform).
  - Every policy has a passing and a failing case (gator Suite / `conftest verify`), and CI is
    checked to really fail on the failing case.
  Rules, in `policy/`:
  - images from `ghcr.io/terrydevops/*` by digest (warn until phases 2-3 are done, then deny);
  - `runAsNonRoot`, seccomp `RuntimeDefault`, resources set, no `privileged` / `hostNetwork`;
  - key custody: only Web3Signer's ServiceAccount may use its Vault role; validator-client pods
    mount no key Secrets;
  - Terraform (for the EKS move): no 0.0.0.0/0 ingress, encrypted buckets.

**Phase 1 status (2026-12-13): done, with these limits.**

- [x] `ci.yml`: `permissions: {}`, per-job grants, actions pinned by SHA (checkout v7.0.1,
      gitleaks-action v3.0.0, trivy-action v0.36.0). Both actions were later replaced by
      `scripts/gitleaks.sh` and `scripts/trivy.sh` running digest-pinned images: the actions
      download the binary with no checksum (gitleaks) or one from the same release (trivy).
- [x] gitleaks on the PR's commits, `.gitleaks.toml` (default rules); `.githooks/pre-commit`,
      enabled with `scripts/hooks.sh` (no Makefile in this repo).
- [x] Trivy `fs` (trivy v0.76.2), fails on HIGH/CRITICAL. No accepted findings
      (`.trivyignore.yaml` is empty); `policy/tests` skipped (fixtures break rules on purpose).
- [x] `scripts/check.sh` as a CI job.
- [x] `policy/`: five ConstraintTemplates, six Constraints, gator v3.24.0 (`scripts/policy.sh`:
      `gator verify`, negative fixtures through `gator test --deny-only`, the rendered
      `ethereum` overlay). Deny: pod-hardening, container-resources, signer-identity,
      validator-no-secrets, init-container-resources. Warn: image-digest (until phases 2-3).
- [x] Negative fixtures: each rule has failing fixtures; CI checks that every failing fixture of
      a deny rule makes the gate exit non-zero (and that warn rules do not).
- [x] Done after the first pass (2026-12-13), tested on the devnet before commit:
      readOnlyRootFilesystem on every upstream client and init container (written paths read
      from each container's overlay upper dir; the JVMs get a `/tmp` emptyDir), the KSV-0014
      entries removed from `.trivyignore.yaml`; requests and memory limits on every init
      container, and `init-container-resources` switched to deny.
- Deferred:
  - Terraform rules (conftest): the Terraform is kind-only today, nothing meaningful to check;
    with the EKS module.
  - Key custody: which Vault role a key config (`kubernetesRole` in the web3signer-keys
    ConfigMaps) names is not checked; Vault refuses a role that does not match the
    service account, so a wrong one fails to load rather than leaks.
  - Only the app overlays are policy-tested (constraints match `ethereum-*`); platform
    namespaces and Helm-rendered addons are not.
  - gator is pinned to Gatekeeper v3.24.0, released 2026-12-09: no cooldown applied, as the
    cooldown length is still open.

### 2. Our own images (half a day)

- `images/duty-exporter/`, `images/rpc-prober/`, `images/rpc-health-sidecar/`: Dockerfile,
  `FROM node:<version>-alpine@sha256:...`, non-root, script copied in (no ConfigMap mount).
  Keep JavaScript; a Go rewrite is a separate piece of work.
- `release.yml` on tag `vX.Y.Z`: build (buildx, `sbom: true`, `provenance: mode=max`), push to
  GHCR, Trivy image scan by digest, `cosign sign` keyless (`id-token: write`).
- Manifests switch to `ghcr.io/terrydevops/...@sha256:...`; ConfigMaps for these scripts removed.

**Phase 2 status (2026-12-13): built and tested locally; first release not cut.**

- [x] `images/duty-exporter`, `images/rpc-prober`, `images/rpc-health-sidecar`:
      `FROM node:26.14.0-alpine@sha256:454d0b04...95a9eb` (index digest, image built 2026-12-04;
      the version the manifests run), npm/yarn/corepack removed, script `0444` owned by
      root, `USER 1000:1000`. Ran with `--read-only --cap-drop ALL`: metrics answer, `/app` and
      `/tmp` not writable. The build context is the script's current directory (one copy).
      Decision 2026-12-13: no `apk upgrade` at build (it made builds depend on the Alpine
      repository at build time). The first base, `node:26.8.1-alpine` (built 2026-08-27), had 12
      fixed HIGH CVEs in busybox, openssl, musl, zlib; moving to node 26.14.0 (alpine 3.25.0)
      clears them: Trivy 0 HIGH/CRITICAL on amd64 and arm64 for all three images. The manifests
      that still run the plain node image use the same tag@digest.
- [x] `release.yml`: tag `v*.*.*` (must be on `main`), job in environment `release`;
      `permissions: {}`, the release job `contents: read`, `packages: write`, `id-token: write`
      (no `attestations: write`: GitHub artifact attestations are not used, the image index that
      cosign signs already contains BuildKit's SBOM and provenance). Actions by SHA: checkout
      v7.0.1, setup-buildx v4.4.1, login v4.8.0, build-push v7.4.0. BuildKit v0.35.1, Trivy
      0.76.2 and cosign v3.1.6 as images pinned by digest. Order: push, Trivy by digest (fails
      before signing), CycloneDX SBOM (Trivy), `cosign sign`, `cosign attest --type cyclonedx`,
      digests in the job summary. `workflow_dispatch`: dry run, `contents: read` only, build to a
      local OCI layout and Trivy, nothing pushed or signed. zizmor (online) and actionlint clean.
- [x] Local run of the same steps (pinned BuildKit, amd64 + arm64, `sbom`, `provenance=mode=max`):
      SPDX SBOM and SLSA provenance attestation manifests in the index, Trivy 0 HIGH/CRITICAL on
      both platforms, CycloneDX 1.7 SBOM with 19 components.
- [x] `scripts/verify-image.sh`: `cosign verify` and `cosign verify-attestation --type cyclonedx`,
      identity `^https://github\.com/terrydevops/k8s-practice/\.github/workflows/release\.yml@refs/tags/v[0-9]+\.[0-9]+\.[0-9]+$`,
      issuer `https://token.actions.githubusercontent.com`, plus workflow repository and trigger
      `push`; digest references only. Shown to reject Trivy's own image, which verifies under
      its own identity (`aquasecurity/trivy/.github/workflows/reusable-release.yaml@refs/tags/v0.76.2`).
- [x] `scripts/deps.sh` checks the `FROM` pins; Dependabot (docker, 7-day cooldown) bumps them.
- Not done yet, in order:
  1. Create the `release` environment (README, recommended settings), then the first tag
     (admin). Check the run's summary, then `scripts/verify-image.sh` on each digest.
  2. Make the three GHCR packages public (or give the cluster pull credentials).
  3. Switch the manifests: `image: ghcr.io/terrydevops/<name>@sha256:<digest>`, drop `command`
     (the image's entrypoint) and the script mounts, remove the scripts from the `rpc-gateway`
     and `duty-exporter` configMapGenerators (keep `haproxy.cfg`); move the scripts into
     `images/<name>/` and the build context with them. Not prepared as a commit now: there is no
     digest to point at, and any image change rolls the pods. The exporters do not touch keys,
     so no validator needs to stop for it.
  4. `image-digest` to deny for these three once the overlay has no `node:` image left.
- Deferred: the SBOM lists Alpine packages, not the Node.js binary itself (Trivy does not
  identify it); node moves to a current release only through a Dependabot PR after the cooldown.
  cosign v3 writes the new Sigstore bundle format: phase 4 must check that the admission
  verifier (Ratify or policy-controller) reads it.

### 3. Third-party intake (half a day)

- `images.lock.yaml`: one entry per upstream image (source ref, resolved digest, layer-1 method).
- `intake.yml` (manual dispatch or on a PR that edits the lock file): resolve digest -> layer-1
  verification -> Trivy -> SBOM (Trivy CycloneDX or Syft) -> copy by digest to GHCR
  (`crane copy`) -> cosign keyless sign + attach the SBOM and the layer-1 result as attestations.
- Overlays reference only the GHCR copies by digest.
- Cooldown: a new upstream version is not taken in until it is N days old (N to decide).

### 4. Admission in the cluster (half a day to a day)

- **Gatekeeper** as an ArgoCD addon in `gitops/addons/`, chart version pinned. The
  ConstraintTemplates and Constraints from `policy/` are synced by ArgoCD (same files gator tests).
- Constraints first with `enforcementAction: dryrun` (Gatekeeper audit lists violations on running
  resources), then `deny` once the audit is clean.
- Fail closed for the `ethereum-*` namespaces; system namespaces excluded explicitly.
- **Signature verification:** Gatekeeper has no built-in image verification. Options:
  - **Ratify** (CNCF sandbox) through Gatekeeper external data: cosign verifier with a keyless
    trust policy (issuer `https://token.actions.githubusercontent.com`, identity regex locked to
    this repo's `release.yml` / `intake.yml`, transparency-log checks on). Stays in the OPA
    family; less mature for keyless, so prove it in dry-run first.
  - Fallback: Sigstore **policy-controller** only for signatures, Gatekeeper for everything else.
  - Not `sigstore/cosign-gatekeeper-provider`: its README says not for production.
- Gatekeeper mutation can add defaults (e.g. `runAsNonRoot`), but the namespace default-deny
  NetworkPolicy has no Gatekeeper "generate" equivalent: keep it in the kustomize base and
  require it with a Constraint.
- Note: the kind cluster needs internet access to reach Rekor during verification.

### 5. Promotion with review (2-3 h)

- Per-environment version files; a release or intake opens a promotion PR per environment.
- `local` merges itself once checks pass; a second environment ("prod") needs human review
  through a GitHub environment with required reviewers.
- ArgoCD keeps pulling from git; nothing pushes into the cluster.

## Dependency and CI/CD attacks (built 2026-12-13)

| Threat (one line) | What the repo does | Deferred |
|---|---|---|
| A moved tag runs new code in CI (tj-actions, March 2025) | Every action pinned to a commit SHA; zizmor (`.github/zizmor.yml`: hash-pin for all, GitHub's own included) fails otherwise | GitHub setting "require SHA-pinned actions" (README, recommended settings) |
| A PR runs its own code with the base repo's token ("pwn request") | No `pull_request_target`; `permissions: {}` at the top, read-only per job, `persist-credentials: false`; zizmor fails on dangerous triggers and leftover credentials | Required reviews and status checks are repository settings, listed in the README, not applied |
| Attacker text (PR title, branch name) pasted into a `run:` script | zizmor template-injection and actionlint untrusted-input checks fail the job | - |
| A poisoned release is adopted the day it ships | Dependabot (Actions, Terraform) with a 7-day cooldown; updates arrive as PRs through the same CI | Same cooldown for upstream images (phase 3) |
| A CI tool swapped at download or a tool image re-tagged | gator and Terraform: release binaries checked against a pinned sha256; every other tool (zizmor, actionlint, gitleaks, trivy, kubeconform, promtool, python, prysmctl, alpine) runs as `name:tag@sha256:...`; `scripts/deps.sh` fails on a tag-only image in `scripts/` or `.githooks/` | Dependabot does not read shell scripts: image digests are bumped by hand (`docker buildx imagetools inspect`); no signature check on the tool images yet (phase 3 intake) |
| Someone weakens the checks in the same PR | `CODEOWNERS` on `.github/`, `scripts/`, `policy/`, fixtures, accepted findings, lockfiles, `gitops/bootstrap/` | Enforced only once code-owner review is required (setting) |
| Dependency confusion / typosquatting in our scripts | The `.mjs` scripts import only `node:` built-ins; `scripts/deps.sh` fails on any other import, non-literal `import()`/`require()`, or a `package.json` without a lockfile | If a script ever needs a package: lockfile, `npm ci --ignore-scripts`, registry pinned in `.npmrc`; or ship it in our own image (phase 2) |
| A Terraform provider swapped or silently upgraded | `.terraform.lock.hcl` in each env; CI runs `terraform init -lockfile=readonly` (pinned Terraform, sha256 checked), so a version or hash change fails without a lockfile diff | Lockfiles hold the `h1:` hash for one platform only; `terraform providers lock -platform=...` for linux and darwin when the EKS envs arrive |
| ArgoCD pulls from a lookalike or unlisted repo, or a chart by range | AppProjects list their sources (no `*`); Gatekeeper `argocd-sources` (deny) allows only this repo at `main` or a commit SHA and the six Helm repos in use at exact chart versions, and keeps the AppProjects inside that list. The root `bootstrap` Application runs in its own project (this repo, namespace `argocd`, AppProjects and ApplicationSets only); `default` is emptied from git | A Helm repo can republish a version with new content: mirror charts to OCI and pin by digest (with phase 3) |
| A change reaches the cluster without a PR (local commit pushed to the mirror) | See "Deploy path" below: only GitHub-signed `origin/main` is published, and ArgoCD verifies the signature | - |

Every check has negative fixtures (`tests/workflows`, `tests/deps`,
`policy/tests/argocd-sources`) that CI proves fail.

## Deploy path: only what GitHub merged (built 2026-12-13)

Found: `scripts/local-git.sh` force-pushed the **local** `main` into the git daemon ArgoCD reads,
so a local commit reached the cluster with no PR, CI or branch rule.

- [x] `local-git.sh` publishes `origin/main` after `git fetch`, only if `git verify-commit`
      (own keyring `.local/gnupg-web-flow`, only the pinned key) reports a good signature whose
      primary key is GitHub's web-flow key `968479A1AFF927E37D1A566BB5690EEEBB952194`
      (`keys/github-web-flow.asc`, from https://github.com/web-flow.gpg; the expired 2017 key is
      left out). A served commit is replaced only by a descendant, unless `--allow-rollback`
      (logged). Every publish and refusal goes to `.local/git/publish.log`. All worktrees publish
      to the main checkout's mirror.
- [x] ArgoCD: the key in `argocd-gpg-keys-cm` (Terraform, argo-cd values); `sourceIntegrity`
      (mode `head`, that key, this repo's URL) on `platform` and `apps` (git) and on `bootstrap`
      (Terraform). `signatureKeys` is deprecated in ArgoCD 3.6 and not used. Helm repos are not
      covered (ArgoCD verifies git only).
- [x] Root app moved off `default` into `bootstrap` (live since 2026-12-13, all 12 Applications
      Synced); `default` emptied (applied live with the same content as git; never pruned).
- [x] `argocd-sources` fails any AppProject that uses this repo without that verification.
- [x] Drill `docs/drills/2026-12-13-deploy-path.md`: local, unsigned and otherwise-signed commits
      not published; rollback refused without the flag; ArgoCD refuses an unsigned and an
      otherwise-signed commit from a throwaway repo, accepts the GitHub-signed one.
- Live state until `main` is GitHub-signed: key loaded, `bootstrap` project with `mode: none`
  (applied with `-var require_signed_commits=false`), `platform` and `apps` without
  `sourceIntegrity` (they come from git). The mirror still serves `afdc7a7` and the script refuses
  it, so nothing new is published until PR #1 is merged.
- Steps to finish, after PR #1 is squash-merged (origin/main then signed by GitHub):
  1. Check what the first publish rolls: `afdc7a7` -> main changes the validator, remote-vc,
     web3signer and beacon manifests (phase 1). Follow the slashing rule: validator and remote-vc
     to 0 first (pause auto-sync on `ethereum-local` while they are scaled down, or selfHeal
     puts them back), then publish, then let ArgoCD bring them back.
  2. Publish with the new script, from the phase-2 worktree until it is merged:
     `scripts/local-git.sh sync` (the copy in the main checkout is still the old one).
  3. `terraform apply` in `envs/local/gitops` with the default `require_signed_commits=true`
     (state in the main checkout): the `bootstrap` project goes to `mode: head`.
  4. After this PR merges and is published, ArgoCD applies `platform`/`apps` with
     `sourceIntegrity` and the `default` lockdown itself. Check: every Application Synced, no
     `ComparisonError`, and `kubectl -n argocd get appproject -o yaml | grep -A6 sourceIntegrity`.
- Not covered: the `apps` ApplicationSet's git generator lists directories from the mirror
  without a signature check (ArgoCD documents none); the Applications it makes are verified, so
  the most an unsigned commit could do is add an Application that cannot sync. Mode `head` checks
  the synced commit only, which is what GitHub signs for a squash merge; `strict` would fail on
  the unsigned history before the first signed merge.

## Trusting the tools, and proving the controls work

### The security tools are part of the supply chain

Gatekeeper, Ratify, gator, conftest, Trivy, cosign, gitleaks and every GitHub Action are
third-party dependencies, usually with more privilege than the workloads: an admission webhook
sees every create request, a CI scanner sees the source and a token. Same rules as any image:

- Pinned: Helm chart versions, image digests, Actions by full commit SHA, CLI versions in
  `.tool-versions` (gator matching the Gatekeeper version in the cluster).
- Verified: check whether each project signs its releases (see its docs) and verify that; the
  tool images go through the same intake as everything else (phase 3).
- Judged before adoption: CNCF maturity, maintainer activity, OpenSSF Scorecard. Ratify is a
  sandbox project: adopt it in dry-run first, keep the policy-controller fallback.
- Least privilege: own namespace, only the RBAC it needs, resource limits; CI jobs with minimal
  `permissions`.
- Upgrades through PRs, after the same cooldown as upstream images; watch the projects'
  security advisories.

Real case: tj-actions/changed-files (March 2025) was a widely used CI tool; workflows pinned by
SHA were not affected.

### Installed is not enforced

- **Negative fixtures:** every policy has a case that must be denied; CI is checked to fail on it
  (some CI setups exit 0 on violations).
- **Control canary in the cluster:** a CronJob that tries to create, in a dedicated namespace,
  a pod with (a) an unsigned image, (b) an image by tag, (c) an image from outside our registry.
  Each must be denied. If any is admitted: alert, and delete it. This monitors the control, not
  the workload.
- **Webhook health:** fail closed for `ethereum-*`, so a down webhook blocks deploys there. Alert
  on Gatekeeper / Ratify availability and webhook latency and error rate; document the
  break-glass for a broken webhook (who may switch a namespace to fail open, for how long, logged).
- **Audit as a metric:** Gatekeeper audit violations exported to Prometheus, on a dashboard, with
  an alert when the count rises.

### Drills (add to `docs/drills/` when built)

| Drill | Expected result |
|---|---|
| Deploy an unsigned image into `ethereum-local-app` | Denied with a clear message |
| Deploy a signed image by tag instead of digest | Denied |
| Re-tag a signed image (same name, new content) and deploy | Denied: digest does not match a signature |
| Image signed by a different repo or workflow identity | Denied: identity does not match |
| Scale Gatekeeper to 0 | `ethereum-*` deploys fail closed; alert fires; other namespaces unaffected |
| Edit a ConfigMap-mounted script (before phase 2) | Not caught: shows why our code must be in the image |
| A PR that violates a policy | CI fails and names the rule |

## Open decisions

- Cooldown length for upstream releases (Dependabot uses 7 days for Actions and Terraform).
- Ratify vs Sigstore policy-controller for signature verification (prove Ratify keyless first).
- Whether admission also verifies upstream signatures directly for vendors that sign, or only ours.
- Whether to add a second (KMS / Vault-held key) signature for the Web3Signer image: two-person
  release for the component that touches keys.
- Rewrite the exporters in Go later, or keep them in JavaScript.
