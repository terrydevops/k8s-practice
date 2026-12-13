# Drill: the deploy path accepts only what GitHub merged, 2026-12-13 (times UTC)

The bypass: ArgoCD reads `git://k8s-practice-git/k8s-practice.git`, which
`scripts/local-git.sh` used to fill by force-pushing the **local** `main`.
Anything committed on this machine reached the cluster without a pull
request, CI or branch rules.

Two checks now, each enough on its own:

1. `scripts/local-git.sh` publishes only `origin/main` after `git fetch`, and
   only if `git verify-commit` finds a good signature by GitHub's web-flow key
   (fingerprint `968479A1AFF927E37D1A566BB5690EEEBB952194`, pinned in
   `keys/github-web-flow.asc` and in the script; own keyring under `.local/`).
   It refuses to move the served `main` to a commit that does not descend from
   it, unless `--allow-rollback` is given (logged).
2. ArgoCD verifies the commit it is about to sync (AppProject
   `sourceIntegrity`, mode `head`, key `B5690EEEBB952194`): `platform`, `apps`
   (`gitops/bootstrap/projects.yaml`) and `bootstrap`, the root app's own
   project (`modules/gitops-bootstrap`). A commit put into the mirror by hand
   is refused.

## A. The publish script

Run in a scratch clone whose `origin` is a local bare repo (so the drill can
"push to origin/main" without touching GitHub) and whose mirror is its own
`.local/git`; `2224f2d` is the real squash merge of PR #2, signed by GitHub.
`sync` does not touch the git daemon. Output as printed (gpg's own lines
left out; the last line of each run names the real URL, but in
this clone the mirror is the clone's own `.local/git`); `%G?` letters come from the
user's keyring, where `E` means "cannot check", `N` "no signature"):

```
## served now: 2224f2d E Dependency and CI/CD attack defenses (stacked on #1) (#2)

## (a) a commit made only on local main
local main: 047ab01 N local only: never reviewed

$ scripts/local-git.sh sync
2026-12-13T09:32:00Z unchanged: origin/main 2224f2d7f7a97418abcfb804b7dda049d1c068e5 is already served
published origin/main @ 2224f2d to git://k8s-practice-git/k8s-practice.git
exit 0
served: 2224f2d E Dependency and CI/CD attack defenses (stacked on #1) (#2)

## (b) an unsigned commit pushed to origin/main (simulates a push that skipped the PR)
origin/main: 047ab01

$ scripts/local-git.sh sync
2026-12-13T09:32:01Z REFUSED: origin/main 047ab01 is not signed by GitHub's web-flow key; nothing published
exit 1
served: 2224f2d E Dependency and CI/CD attack defenses (stacked on #1) (#2)

## (c) a commit signed by another key
origin/main: a2d0723 E(own keyring) signed, but not by GitHub

$ scripts/local-git.sh sync
2026-12-13T09:32:01Z REFUSED: origin/main a2d0723 is not signed by GitHub's web-flow key; nothing published
exit 1
served: 2224f2d E Dependency and CI/CD attack defenses (stacked on #1) (#2)

## (d) rollback: origin/main reset to an older signed commit than the one served
served: a2d0723 E signed, but not by GitHub   origin/main: 2224f2d (ancestor)

$ scripts/local-git.sh sync
2026-12-13T09:32:02Z REFUSED: origin/main 2224f2d does not descend from the served a2d0723; nothing published (--allow-rollback replaces it)
exit 1

$ scripts/local-git.sh sync --allow-rollback
2026-12-13T09:32:02Z ROLLBACK allowed by --allow-rollback: served a2d0723215bced0126d079623221e514fa54bb9a replaced by 2224f2d7f7a97418abcfb804b7dda049d1c068e5
2026-12-13T09:32:02Z published origin/main 2224f2d7f7a97418abcfb804b7dda049d1c068e5 (signed by web-flow 968479A1AFF927E37D1A566BB5690EEEBB952194)
published origin/main @ 2224f2d to git://k8s-practice-git/k8s-practice.git
exit 0
served: 2224f2d E Dependency and CI/CD attack defenses (stacked on #1) (#2)

## (e) the pinned key file swapped

$ scripts/local-git.sh sync
2026-12-13T09:32:02Z REFUSED: keys/github-web-flow.asc holds '26675C902B314D7F9A79F9C14CEFA3CEF08B0FD4', expected 968479A1AFF927E37D1A566BB5690EEEBB952194
exit 1

## publish.log
2026-12-13T09:32:00Z published origin/main 2224f2d7f7a97418abcfb804b7dda049d1c068e5 (signed by web-flow 968479A1AFF927E37D1A566BB5690EEEBB952194)
2026-12-13T09:32:00Z unchanged: origin/main 2224f2d7f7a97418abcfb804b7dda049d1c068e5 is already served
2026-12-13T09:32:01Z REFUSED: origin/main 047ab01 is not signed by GitHub's web-flow key; nothing published
2026-12-13T09:32:01Z REFUSED: origin/main a2d0723 is not signed by GitHub's web-flow key; nothing published
2026-12-13T09:32:02Z REFUSED: origin/main 2224f2d does not descend from the served a2d0723; nothing published (--allow-rollback replaces it)
2026-12-13T09:32:02Z ROLLBACK allowed by --allow-rollback: served a2d0723215bced0126d079623221e514fa54bb9a replaced by 2224f2d7f7a97418abcfb804b7dda049d1c068e5
2026-12-13T09:32:02Z published origin/main 2224f2d7f7a97418abcfb804b7dda049d1c068e5 (signed by web-flow 968479A1AFF927E37D1A566BB5690EEEBB952194)
2026-12-13T09:32:02Z REFUSED: keys/github-web-flow.asc holds '26675C902B314D7F9A79F9C14CEFA3CEF08B0FD4', expected 968479A1AFF927E37D1A566BB5690EEEBB952194
```

| Case | Result |
|---|---|
| (a) commit only on local `main` | not published; `origin/main` (2224f2d) stays served |
| (b) unsigned commit on `origin/main` (a push that skipped the PR) | refused, exit 1 |
| (c) commit signed by another key | refused, exit 1 |
| (d) `origin/main` moved back to an older commit | refused; published only with `--allow-rollback`, logged as ROLLBACK |
| (e) the pinned key file replaced | refused: fingerprint does not match the one in the script |

On the real repo (origin/main is still `afdc7a7`, from before GitHub merges
were signed), the script refuses and the served commit stays as it was:

```
$ scripts/local-git.sh sync
2026-12-13T09:32:07Z REFUSED: origin/main afdc7a7 is not signed by GitHub's web-flow key; nothing published
exit 1
```

## B. ArgoCD refuses an unsigned commit

Not done on the real Applications (the mirror still serves the unsigned
`afdc7a7`, so turning verification on there would stop every sync). Instead:
the web-flow key was added to ArgoCD (`terraform apply` in
`envs/local/gitops`, `require_signed_commits=false` for now; ArgoCD's
keyring then listed `968479A1AFF927E37D1A566BB5690EEEBB952194`), then a
throwaway bare repo `drill-signing.git` was served by the same git daemon with
three branches:

| Branch | Commit | Signed by |
|---|---|---|
| `signed` | `2224f2d` | GitHub web-flow (PR #2's squash merge) |
| `unsigned` | `d349baf` | nobody |
| `other-key` | `f0c608d` (empty commit on `2224f2d`) | a throwaway ed25519 key made for the drill |

A throwaway AppProject `drill-signing` (the same `sourceIntegrity` as the
real projects, for this repo URL; destinations only an empty namespace
`drill-signing`, kinds only ConfigMap) and one Application per branch, with
no sync policy, rendering `policy/tests/pod-hardening/allowed.yaml`.
Status after one refresh:

```
drill-signing-other-key: sync=OutOfSync rev=f0c608dabfd8461ddb21d702c5dee2fb85a6e235
  ComparisonError: GIT/GPG: Failed verifying revision f0c608dabfd8461ddb21d702c5dee2fb85a6e235 by 'Task <>': signed with key not in keyring (key_id=4D024267210C4CBA)
drill-signing-signed: sync=OutOfSync rev=2224f2d7f7a97418abcfb804b7dda049d1c068e5
drill-signing-unsigned: sync=OutOfSync rev=d349baf290c28899a10ac68e2682ada869a4d944
  ComparisonError: GIT/GPG: Failed verifying revision d349baf290c28899a10ac68e2682ada869a4d944 by 'Task <>': unsigned (key_id=)
```

- `signed`: verified, rendered (one Deployment, never synced: the project
  allows neither its namespace nor its kind).
- `unsigned` and `other-key`: `ComparisonError: GIT/GPG: Failed verifying
  revision ...`. With a comparison error ArgoCD does not sync. (`by 'Task <>'`
  is the commit's author.)

The project, the three Applications and `drill-signing.git` were deleted
afterwards; no namespace was created.

## What is left

- Verification is off (`mode: none`) on the live `bootstrap` project, and the
  live `platform` and `apps` projects have no `sourceIntegrity` yet (they come
  from git, through a signed `main`). Steps to turn it on after PR #1 is merged
  are in `docs/plans/supply-chain-plan.md` ("Deploy path").
- The `apps` ApplicationSet's git generator reads the directory list from the
  mirror; ArgoCD documents no signature check for generators. The Applications
  it creates are verified, so an unsigned commit can at most add an
  Application that then cannot sync.
- Mode `head` checks the commit being synced, not its history; that is what
  GitHub signs for a squash merge. `strict` would fail on the unsigned history
  before the first signed merge.
