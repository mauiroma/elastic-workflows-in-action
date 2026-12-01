terraform {
  required_version = ">= 1.3"
  required_providers {
    ec = {
      source  = "elastic/ec"
      version = ">= 0.12.0"
    }
  }
}

# Elastic Cloud API key: export EC_API_KEY=... (Cloud console > Organization > API keys)
provider "ec" {}
