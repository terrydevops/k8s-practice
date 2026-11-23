# k8s-practice

One Kubernetes platform layout that runs locally on kind today and is built to
move to EKS (and GKE) by swapping one Terraform module. The workload is an
Ethereum proof-of-stake devnet: besu + teku, and a separate validator client.

It follows the rule from eks-practice v2:

> **Terraform = the cluster and the GitOps bootstrap. ArgoCD = everything in the cluster.**

## Layers

```
envs/local/cluster   terraform   kind cluster (1 control plane, 2 workers in two fake zones)
        │ local state
envs/local/gitops    terraform   ArgoCD (Helm) + cluster metadata + root app-of-apps
        │ git
gitops/bootstrap     argocd      AppProjects + the apps ApplicationSet
gitops/apps/*        argocd      workloads: base + one overlay per environment
```

Moving to EKS means a `modules/cluster-eks` with the same outputs, an
`envs/aws/` that uses it, and an `overlays/eks` (storage class `gp3`, IAM
through Pod Identity, a load balancer). Nothing in `base/` changes.

## Layout

```
modules/
  cluster-kind/        kind cluster; outputs endpoint, credentials, gitops_metadata
  gitops-bootstrap/    from eks-practice v2 (GitOps Bridge); repo URL and chart are inputs
envs/local/{cluster,gitops}/
gitops/
  bootstrap/           AppProjects (platform / apps), apps ApplicationSet
  apps/ethereum/
    base/              node StatefulSet (besu + teku), validator StatefulSet
    overlays/local/    genesis ConfigMap for this chain
chain/                 consensus config and EL genesis template (from eth-practice)
scripts/
  gen-genesis.sh       new chain genesis into overlays/local/genesis
  local-git.sh         serves this repo to ArgoCD inside the kind network
```

## Run

```bash
(cd envs/local/cluster && terraform init && terraform apply)
scripts/local-git.sh                      # needs a commit on main
(cd envs/local/gitops  && terraform init && terraform apply)
export KUBECONFIG=~/.kube/k8s-practice.yaml
kubectl -n argocd get applications
kubectl -n ethereum-local-app get pods
```

After a change: commit, then `scripts/local-git.sh sync`. ArgoCD polls every 30s.

UIs: `scripts/ui.sh` port-forwards ArgoCD (8080), Grafana (3002), Prometheus
(9092) and Alertmanager (9094), and prints the commands that read the logins.

## Monitoring

- **kube-prometheus-stack** (`gitops/addons/`), deployed by ArgoCD like any
  other addon. It finds ServiceMonitors, PodMonitors and rules in every namespace.
- **The app owns its monitoring** (`apps/ethereum/base/monitoring.yaml`):
  ServiceMonitors set `job` to `besu`, `teku` and `prysm-validator`, so the
  eth-practice alert rules and dashboards work unchanged. Grafana loads the
  dashboards from a labelled ConfigMap into an "Ethereum" folder.
- **ArgoCD is monitored too** (`gitops/platform/monitoring-config/`): its
  metrics Services are scraped, with alerts for an app out of sync for 30
  minutes, a degraded app, and repeated sync failures.
- **The Grafana admin login** comes from a Secret that Terraform creates in the
  gitops layer: generated, held in local state, never in git.
- **Second pair and RPC** (from eth-practice): geth and the eleven lighthouse
  dashboards, the per-pair API, EL comparison, state growth and remote-signing
  boards; peer-count, geth and validator-monitor alerts. Host, container,
  Prometheus and Alertmanager alerts and boards come from kube-prometheus-stack.
- Left out on purpose: the kind-only noise (etcd, scheduler,
  controller-manager, kube-proxy targets, the NTP sync rule).
- **SLOs** (`apps/ethereum/base/slo.yaml`): staking effectiveness 99% (correct
  target votes / expected, from teku's validator performance tracker) and
  engine API 99.9%, with multi-window burn-rate alerts. An epoch teku has no
  data on produces no sample, so a gap is not counted as a failure.
- **Alert routing** (kube-prometheus-stack values, `platform/alerting/`): page
  and ticket receivers (our rules say page/ticket, the chart's say
  critical/warning), inhibition (NodeDown hides its symptoms; ChainStalled
  hides the staking ones), a local sink that logs and counts every
  notification, and a dead man's switch on the Watchdog heartbeat.
- **Logs**: Loki (single binary) and Alloy (one replica tailing pods through
  the API); the `service` label is the container name, so the eth-practice
  logs dashboard works unchanged.

## Remote signing (`apps/ethereum/base/remote-signer.yaml`)

```
remote-vc (teku VC, 1 replica, doppelganger detection)
     │ sign requests              ← NetworkPolicy: only remote-vc gets in
web3signer ×2 (all active)
     │ check, then record         ← NetworkPolicy: only web3signer gets in
slashing-pg (CloudNativePG: 1 primary + 2 sync standbys, one DB for every signer)
```

- Validators 0-47 sign in prysm; 48-63 through web3signer.
- **Stop first.** One commit removed keys 48-63 from prysm and was checked
  (48 validators reported); the next started the remote client, which waits
  2 epochs for doppelgangers before it signs. A production move would also
  import the EIP-3076 slashing-protection history.
- **No keys in git.** Interop keys come from their index, so an init container
  derives them at start into a memory-backed volume (checked: the 16 public
  keys equal validators 48-63 on chain).
- **Schema in step with the image.** An init container copies the migrations
  out of the web3signer image that runs, and Flyway applies them.
- **Bootstrap secrets** (Grafana admin, slashing-db login) are generated by
  Terraform in `envs/local/gitops` and never stored in git; on EKS they would
  come from Secrets Manager through External Secrets.
- `RemoteVcDutiesStalled` is fixed from eth-practice: there, `sum(...) and
  metric` could never match (sum drops the labels), so the alert could not
  fire. Here it is `and on()`.

## Slashing database on CloudNativePG (`apps/ethereum/base/slashing-pg.yaml`)

- Three instances, synchronous replication "any 1" of two standbys,
  `dataDurability: required` (no standby left: writes block, signing stops,
  the safe direction), `failoverQuorum` before a promotion.
- Moved from the single-instance database with all signing stopped, by
  importing it; the history matched on every count before signing resumed.
- Failover drill: primary killed, standby promoted in 20 s, no record lost,
  one block missed. Report: `docs/drills/2026-11-22-slashing-db.md`.
- Alerts in terms of signing: no writable primary, no sync standby (page),
  one standby missing (ticket).

## Archive RPC (`apps/ethereum/base/rpc-gateway.yaml`)

From eth-practice: haproxy in front of geth (API key per tenant, rate limits,
debug_/trace_ on a capped pool, node-control methods refused), a freshness
sidecar in its pod that weights geth by its lag behind besu (behind the
clock when besu is down), and a prober that measures availability, latency
and correctness through the gateway; its cross-client hash check compares
below both heads, so a chain split shows as a mismatch. Tenant keys are a
Secret made by Terraform.

## Beacon API failover (`apps/ethereum/base/beacon-lb.yaml`)

Prysm checks its beacon node once per slot and never fails back, so a dead
teku cost proposals for up to 12 s. `beacon-lb` (two haproxy replicas) is
its only endpoint: teku first, lighthouse as backup, 500 ms checks, failed
connections retried on the backup. The remote VC (teku) fails over per
request on its own and talks to the beacon nodes directly.

## Keys in Vault, two signer groups (`gitops/addons/vault.yaml`, `scripts/vault.sh`)

No validator client holds a private key. Each client has its own Web3Signer
group (2 replicas each): prysm (keys 0-47) uses `web3signer-prysm`, the teku
remote VC (48-63) uses `web3signer`. Each client lists its own public keys,
so no key is on two clients. Each group logs in to Vault with its own service
account (kubernetes auth, projected token with audience `vault`) and can read
only its own keys; both share one slashing database. Key configs in git hold
no secret. Vault: raft, one replica, manual unseal (`scripts/vault.sh
unseal`, then `reload-signers`); init output in `~/.config/k8s-practice/`,
outside git. UI on http://localhost:8200 (`scripts/ui.sh`).

## SLOs with Pyrra (`apps/ethereum/base/slo-pyrra.yaml`)

Engine API for both pairs (99.9%), remote-VC duties (99%), RPC availability
(99.9%) and RPC latency (95% of point reads under 300 ms, traces under 10 s)
are ServiceLevelObjectives;
Pyrra generates their burn-rate rules, an alert when the SLI metric goes
missing, and a UI (`localhost:9444`). Pyrra's ratio indicator needs counters,
so the staking-effectiveness SLO (teku's per-epoch gauges) stays hand-written.

## Drills (`gitops/chaos/`, Chaos Mesh)

Started by hand, never synced automatically. Reports in `docs/drills/`:

- **Kill the beacon pair**: pod Ready in 12 s, but 68 s without blocks.
  Ready is not working. Also showed `RemoteVcEventStreamFlapping` firing on a
  single restart; retuned and tested.
- **Kill it again with a second pair**: no empty slot, but the chain split in
  two (the restarted pair came back on a new IP and nobody dialed it); only
  `CLPeersZero` noticed. Fixed so whichever pair restarts dials the other by
  DNS name, plus a teku rate limit that kept dropping the catching-up
  lighthouse and a geth discovery table that held the old IP. Verified: no
  empty slot, no split, both links back within 36 s.
- **Cut web3signer off its database** for 3 minutes: slashable messages
  (attestations, blocks) fail closed, the rest carry on, signing resumes by
  itself, 0 refused signatures.

## Checks (`scripts/check.sh`)

Every kustomize directory rendered and checked with `kubeconform -strict`
(Kubernetes and CRD schemas), every PrometheusRule parsed by promtool, and
the unit tests in `tests/rules` run. Each tool runs in a pinned container.
The tests pin down today's bugs, and each was shown to fail on the buggy
version: the alert that could never fire, the SLO gap that paged, the
no-primary alert that could never fire, a page on every validator-client
restart, and "flapping" on a single restart.

## Design choices

- **besu and teku in one pod.** The Engine API stays on localhost and the JWT
  is generated per pod start into a memory-backed volume, so it is never stored.
  The pair is scheduled and moved as a unit. Cost: updating either image
  restarts both.
- **StatefulSets with volume claim templates.** Each replica keeps its chain
  data and its name across restarts.
- **The validator client is its own StatefulSet with one replica.** A key set
  must never be live twice. A StatefulSet replaces its pod only after the old
  one is gone; a Deployment would surge a second pod during a rollout.
- **No PodDisruptionBudget on the validator.** With one replica it would block
  every node drain; a minute of missed duties costs less.
- **Genesis is in git.** It is the chain's identity. The beacon state is 2.7 MB
  (mainnet preset) and gzips to about 14 KB, which fits a ConfigMap; an init
  container unpacks it.
- **Restricted Pod Security** on the workload namespace: non-root, no privilege
  escalation, all capabilities dropped, RuntimeDefault seccomp.
- **terminationGracePeriodSeconds: 120** on the clients, so they flush their
  databases on shutdown.

Keys are prysm's interop keys: devnet only, never real funds.
