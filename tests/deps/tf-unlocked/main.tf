# Negative fixture (scripts/deps.sh): the provider is not in the lockfile.
terraform {
  required_providers {
    random = {
      source  = "hashicorp/random"
      version = "3.9.1"
    }
  }
}
