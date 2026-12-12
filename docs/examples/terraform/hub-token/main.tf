# A set of appliance VMs that run Traefik Hub.
#
# The Hub token comes from the environment, not from a file:
#   export TF_VAR_hub_token=<Traefik Hub token>
# The OpenTofu state holds the token. Keep the state encrypted.
# A new token changes cloud_config, so the next apply replaces the VMs.

terraform {
  required_version = ">= 1.9"

  required_providers {
    nutanix = {
      source  = "nutanix/nutanix"
      version = "~> 2.5"
    }
  }
}

provider "nutanix" {}

variable "hub_token" {
  description = "The Traefik Hub token."
  type        = string
  sensitive   = true
}

locals {
  subnet_ext_id = "<extId of the overlay subnet of the VMs>"
}

data "nutanix_subnet_v2" "appliance" {
  ext_id = local.subnet_ext_id
}

module "lb" {
  source = "github.com/traefik-workshops/traefik-appliance//terraform/modules/nutanix-flow-lb?ref=v0.1.0-alpha.4"

  name       = "edge-hub"
  vpc_ext_id = data.nutanix_subnet_v2.appliance.vpc_reference
  vip = {
    subnet_ext_id = "<extId of the subnet of the VIP>"
    address       = "192.0.2.11"
  }
  ports = [{ port = 443 }]
}

module "appliance" {
  source = "github.com/traefik-workshops/traefik-appliance//terraform/modules/nutanix-appliance?ref=v0.1.0-alpha.4"

  name              = "edge-hub"
  appliance_version = "v0.1.0-alpha.4"
  image = {
    url    = "https://github.com/traefik-workshops/traefik-appliance/releases/download/v0.1.0-alpha.4/traefik-appliance-0.1.0-alpha.4-x86_64.qcow2"
    sha256 = "<sha256 of the qcow2, from SHA256SUMS of the release>"
  }
  vm_count        = 2
  cluster_ext_id  = "<extId of the AHV cluster>"
  subnet_ext_id   = local.subnet_ext_id
  category_ext_id = module.lb.category_ext_id
  cloud_config = templatefile("${path.module}/cloud-config.yaml.tftpl", {
    hub_token = var.hub_token
  })
}

output "vip" {
  value = module.lb.vip
}
