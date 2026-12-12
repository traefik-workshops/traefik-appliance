# A set of appliance VMs that you roll out to a new version.
#
# Keep appliance_version and image_sha256 in terraform.tfvars. Start from
# terraform.tfvars.example.
#
# To roll out a new version:
# 1. Read the release notes of the new version.
# 2. In terraform.tfvars, set appliance_version and image_sha256 to the values
#    of the new release.
# 3. Run tofu plan. It shows new VMs and the deletion of the old VMs.
# 4. Run tofu apply. It creates the new VMs, waits until they are HEALTHY,
#    drains the old VMs, and then deletes them.
#
# To replace the VMs with the same version, for example after a change of the
# static file in Git, change config_generation.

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

variable "appliance_version" {
  description = "The appliance version, without the v of the tag, for example 0.1.0-alpha.4."
  type        = string
}

variable "image_sha256" {
  description = "The SHA-256 of the qcow2 of appliance_version, from SHA256SUMS of the release."
  type        = string
}

variable "config_generation" {
  description = "Change it to replace the VMs with the same version."
  type        = string
  default     = ""
}

locals {
  subnet_ext_id = "<extId of the overlay subnet of the VMs>"
  release_url   = "https://github.com/traefik-workshops/traefik-appliance/releases/download/v${var.appliance_version}"
}

data "nutanix_subnet_v2" "appliance" {
  ext_id = local.subnet_ext_id
}

module "lb" {
  source = "github.com/traefik-workshops/traefik-appliance//terraform/modules/nutanix-flow-lb?ref=v0.1.0-alpha.4"

  name       = "edge"
  vpc_ext_id = data.nutanix_subnet_v2.appliance.vpc_reference
  vip = {
    subnet_ext_id = "<extId of the subnet of the VIP>"
    address       = "192.0.2.10"
  }
  ports = [{ port = 443 }]
}

module "appliance" {
  source = "github.com/traefik-workshops/traefik-appliance//terraform/modules/nutanix-appliance?ref=v0.1.0-alpha.4"

  name              = "edge"
  appliance_version = "v${var.appliance_version}"
  image = {
    url    = "${local.release_url}/traefik-appliance-${var.appliance_version}-x86_64.qcow2"
    sha256 = var.image_sha256
  }
  vm_count          = 2
  cluster_ext_id    = "<extId of the AHV cluster>"
  subnet_ext_id     = local.subnet_ext_id
  category_ext_id   = module.lb.category_ext_id
  cloud_config      = file("${path.module}/cloud-config.yaml")
  config_generation = var.config_generation
  # Give drain_delay a value larger than interval x unhealthy_threshold of the
  # health check of the session: 5 x 3 = 15 seconds with the default values.
  drain_delay = 25
}

output "generation" {
  value = module.appliance.generation
}

output "vms" {
  value = module.appliance.vms
}
