variable "environment" {
  description = "Environment name, also a label on the ArgoCD cluster Secret."
  type        = string
}

variable "gitops_metadata" {
  description = "Metadata map from the cluster layer, written as ArgoCD cluster Secret annotations."
  type        = map(string)
}

variable "addons" {
  description = "Addon enable flags consumed by the addons ApplicationSet."
  type        = map(string)
  default     = {}
}

variable "repo_url" {
  description = "Git repository ArgoCD reads gitops/ from."
  type        = string
}

variable "revision" {
  description = "Branch, tag or commit ArgoCD follows."
  type        = string
  default     = "main"
}

variable "argocd_chart_version" {
  description = "argo-cd Helm chart version (argoproj/argo-helm)."
  type        = string
}

variable "argocd_values" {
  description = "Helm values for the argo-cd chart, as YAML strings."
  type        = list(string)
  default     = []
}
