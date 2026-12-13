# Negative fixture (scripts/deps.sh): the lockfile's hashes are not those of the package the registry serves.
terraform {
  required_providers {
    random = {
      source  = "hashicorp/random"
      version = "3.9.1"
    }
  }
}
