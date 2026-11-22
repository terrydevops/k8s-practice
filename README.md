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
- Left out on purpose: peer-count alerts (a one-node devnet has no peers), and
  the kind-only noise (etcd, scheduler, controller-manager, kube-proxy targets,
  the NTP sync rule).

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
