# The cluster contract. A future cluster-eks module outputs the same names.
output "cluster_name" {
  value = kind_cluster.this.name
}

output "endpoint" {
  value = kind_cluster.this.endpoint
}

output "cluster_ca_certificate" {
  value     = kind_cluster.this.cluster_ca_certificate
  sensitive = true
}

output "client_certificate" {
  value     = kind_cluster.this.client_certificate
  sensitive = true
}

output "client_key" {
  value     = kind_cluster.this.client_key
  sensitive = true
}

output "kubeconfig_path" {
  value = kind_cluster.this.kubeconfig_path
}

# Written onto the ArgoCD cluster Secret, the way cluster-eks passes region and IAM roles.
output "gitops_metadata" {
  value = {
    cluster_name  = kind_cluster.this.name
    provider      = "kind"
    storage_class = "standard"
  }
}
