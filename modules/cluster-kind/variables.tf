variable "name" {
  description = "Cluster name (kind prefixes its node containers with it)."
  type        = string
}

variable "node_image" {
  description = "kindest/node image; pins the Kubernetes version."
  type        = string
  default     = "kindest/node:v1.35.0"
}

variable "workers" {
  description = "Worker nodes, each in its own fake zone."
  type        = number
  default     = 2
}

variable "kubeconfig_path" {
  description = "Where kind writes the kubeconfig for this cluster."
  type        = string
}
