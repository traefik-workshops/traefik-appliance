terraform {
  required_version = ">= 1.9"

  required_providers {
    nutanix = {
      source  = "nutanix/nutanix"
      version = "~> 2.5"
    }
  }
}

# The provider and the scripts of the modules read NUTANIX_ENDPOINT,
# NUTANIX_PORT, NUTANIX_USERNAME, NUTANIX_PASSWORD and NUTANIX_INSECURE.
provider "nutanix" {}
