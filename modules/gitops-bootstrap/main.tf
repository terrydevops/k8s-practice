# GitOps bootstrap, from eks-practice v2. The ONLY layer that touches the
# cluster (helm/kubernetes providers). Three things, via the GitOps Bridge:
#   1. install ArgoCD (helm)
#   2. write the cluster metadata from the cluster layer onto the ArgoCD
#      cluster Secret as annotations (the "bridge")
#   3. create the root app-of-apps pointing at gitops/bootstrap
# After this, ArgoCD manages everything in the cluster from git. Terraform
# never installs another chart.
#
# Changed from eks-practice v2: the repo URL, revision and ArgoCD chart are
# inputs, so the same module serves a local git server and a hosted one.
module "gitops_bridge_bootstrap" {
  source  = "gitops-bridge-dev/gitops-bridge/helm"
  version = "0.1.0"

  cluster = {
    cluster_name = var.gitops_metadata.cluster_name
    environment  = var.environment
    metadata     = var.gitops_metadata
    addons       = var.addons
  }

  argocd = {
    chart_version = var.argocd_chart_version
    values        = var.argocd_values
  }

  apps = {
    bootstrap = templatefile("${path.module}/bootstrap-app.yaml.tftpl", {
      repo_url = var.repo_url
      revision = var.revision
    })
  }

  install = true
}
