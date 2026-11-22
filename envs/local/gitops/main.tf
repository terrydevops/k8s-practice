# local / gitops layer: installs ArgoCD on the kind cluster and points it at
# this repository, served inside the docker network by scripts/local-git.sh.
terraform {
  required_version = "~> 1.8"
  backend "local" {
    path = "terraform.tfstate"
  }
}

data "terraform_remote_state" "cluster" {
  backend = "local"
  config = {
    path = "../cluster/terraform.tfstate"
  }
}

locals {
  c = data.terraform_remote_state.cluster.outputs
}

provider "helm" {
  kubernetes {
    host                   = local.c.endpoint
    cluster_ca_certificate = local.c.cluster_ca_certificate
    client_certificate     = local.c.client_certificate
    client_key             = local.c.client_key
  }
}

provider "kubernetes" {
  host                   = local.c.endpoint
  cluster_ca_certificate = local.c.cluster_ca_certificate
  client_certificate     = local.c.client_certificate
  client_key             = local.c.client_key
}

module "gitops" {
  source          = "../../../modules/gitops-bootstrap"
  environment     = "local"
  gitops_metadata = local.c.gitops_metadata

  # git daemon container on the kind network (scripts/local-git.sh)
  repo_url = "git://k8s-practice-git/k8s-practice.git"
  revision = "main"

  argocd_chart_version = "10.15.0"
  argocd_values = [yamlencode({
    configs = {
      params = {
        # local only: plain HTTP behind kubectl port-forward
        "server.insecure" = true
      }
      cm = {
        # poll the local git server every 30s instead of the 3m default
        "timeout.reconciliation" = "30s"
      }
    }
    dex           = { enabled = false }
    notifications = { enabled = false }
  })]
}
