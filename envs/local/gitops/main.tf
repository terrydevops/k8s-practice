# local / gitops layer: installs ArgoCD on the kind cluster and points it at
# this repository, served inside the docker network by scripts/local-git.sh.
terraform {
  required_version = "~> 1.8"
  required_providers {
    random = {
      source  = "hashicorp/random"
      version = "3.9.1"
    }
  }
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

# Off only while the served main is not yet signed (before the first merge
# through GitHub): terraform apply -var require_signed_commits=false
variable "require_signed_commits" {
  type    = bool
  default = true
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

  # main is published only when GitHub signed it (scripts/local-git.sh);
  # ArgoCD checks the same signature before it syncs (AppProject
  # sourceIntegrity: the root project here, platform and apps in
  # gitops/bootstrap/projects.yaml). Key: GitHub's web-flow key,
  # fingerprint 968479A1AFF927E37D1A566BB5690EEEBB952194.
  signing_keys = {
    B5690EEEBB952194 = file("${path.module}/../../../keys/github-web-flow.asc")
  }
  require_signed_commits = var.require_signed_commits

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
    # metrics Services for Prometheus; the ServiceMonitors live in gitops/addons,
    # because their CRD arrives later, with kube-prometheus-stack
    controller     = { metrics = { enabled = true } }
    server         = { metrics = { enabled = true } }
    repoServer     = { metrics = { enabled = true } }
    applicationSet = { metrics = { enabled = true } }
  })]
}

# Bootstrap secret: Grafana's admin login. Generated here, kept in local state,
# never in git. (On EKS this would come from Secrets Manager through External
# Secrets.) Without a fixed secret the chart renders a new random password on
# every ArgoCD sync and keeps restarting Grafana.
resource "random_password" "grafana_admin" {
  length  = 24
  special = false
}

resource "kubernetes_namespace" "monitoring" {
  metadata {
    name = "monitoring"
  }
}

resource "kubernetes_secret" "grafana_admin" {
  metadata {
    name      = "grafana-admin"
    namespace = kubernetes_namespace.monitoring.metadata[0].name
  }
  data = {
    admin-user     = "admin"
    admin-password = random_password.grafana_admin.result
  }
}

# Bootstrap secret: the web3signer slashing-protection database login. Same
# pattern as Grafana's. The namespace belongs to ArgoCD (the apps
# ApplicationSet creates it), so this only adds a Secret into it.
resource "random_password" "slashing_db" {
  length  = 32
  special = false
}

resource "kubernetes_secret" "slashing_db" {
  metadata {
    name      = "slashing-db"
    namespace = "ethereum-local-app"
  }
  # CloudNativePG reads the database owner's login from a basic-auth Secret
  type = "kubernetes.io/basic-auth"
  data = {
    username = "web3signer"
    password = random_password.slashing_db.result
  }
}

# Bootstrap secret: the RPC gateway's API keys, one per tenant (eth-practice
# generated these into .env with scripts/gen-identities.mjs). haproxy maps
# each key to a tenant; the prober uses its own.
resource "random_password" "gateway_key" {
  for_each = toset(["prober", "compliance", "forensics"])
  length   = 32
  special  = false
}

resource "kubernetes_secret" "gateway_keys" {
  metadata {
    name      = "rpc-gateway-keys"
    namespace = "ethereum-local-app"
  }
  data = {
    for tenant, key in random_password.gateway_key :
    "GATEWAY_KEY_${upper(tenant)}" => key.result
  }
}
