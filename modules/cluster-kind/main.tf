# Local cluster. Same contract as a cloud cluster module: it outputs an API
# endpoint and credentials, and the gitops layer above does not care which
# module produced them.
resource "kind_cluster" "this" {
  name            = var.name
  node_image      = var.node_image
  wait_for_ready  = true
  kubeconfig_path = var.kubeconfig_path

  kind_config {
    kind        = "Cluster"
    api_version = "kind.x-k8s.io/v1alpha4"

    node {
      role = "control-plane"
    }

    # Workers carry a zone label, so topology spread and anti-affinity behave
    # the way they would across availability zones on EKS or GKE.
    dynamic "node" {
      for_each = range(var.workers)
      content {
        role = "worker"
        labels = {
          "topology.kubernetes.io/zone" = "local-${node.key + 1}"
        }
      }
    }
  }
}
