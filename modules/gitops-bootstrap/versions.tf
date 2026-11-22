terraform {
  required_version = "~> 1.8"
  required_providers {
    # pinned to the versions eks-practice v2 ran with
    helm = {
      source  = "hashicorp/helm"
      version = "2.17.0"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "2.38.0"
    }
  }
}
