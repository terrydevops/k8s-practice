# local / cluster layer: creates the kind cluster. No helm or kubernetes
# providers here; the only layer that touches the cluster is ../gitops.
terraform {
  required_version = "~> 1.8"
  # local state on purpose: this env lives and dies on one laptop
  backend "local" {
    path = "terraform.tfstate"
  }
}

module "cluster" {
  source          = "../../../modules/cluster-kind"
  name            = "k8s-practice"
  workers         = 2
  kubeconfig_path = pathexpand("~/.kube/k8s-practice.yaml")
}

output "cluster_name" {
  value = module.cluster.cluster_name
}

output "endpoint" {
  value = module.cluster.endpoint
}

output "cluster_ca_certificate" {
  value     = module.cluster.cluster_ca_certificate
  sensitive = true
}

output "client_certificate" {
  value     = module.cluster.client_certificate
  sensitive = true
}

output "client_key" {
  value     = module.cluster.client_key
  sensitive = true
}

output "kubeconfig_path" {
  value = module.cluster.kubeconfig_path
}

output "gitops_metadata" {
  value = module.cluster.gitops_metadata
}
