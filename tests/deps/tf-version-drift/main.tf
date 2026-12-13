# Negative fixture (scripts/deps.sh): the required version does not match the locked one (3.9.1).
terraform {
  required_providers {
    random = {
      source  = "hashicorp/random"
      version = "3.9.0"
    }
  }
}
