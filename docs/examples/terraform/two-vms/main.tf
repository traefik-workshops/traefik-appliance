# A set of 2 appliance VMs behind a Flow load balancer session.
#
# 1. Replace each <...> value.
# 2. Copy a document from ../../cloud-config/ to cloud-config.yaml.
# 3. Set NUTANIX_ENDPOINT, NUTANIX_USERNAME and NUTANIX_PASSWORD.
# 4. Run tofu init and tofu apply.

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

locals {
  subnet_ext_id = "<extId of the overlay subnet of the VMs>"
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
  # Declare all entry point ports now. A change later replaces the session,
  # and the VIP is down during the change.
  ports = [{ port = 443 }]
}

module "appliance" {
  source = "github.com/traefik-workshops/traefik-appliance//terraform/modules/nutanix-appliance?ref=v0.1.0-alpha.4"

  name              = "edge"
  appliance_version = "v0.1.0-alpha.4"
  image = {
    url    = "https://github.com/traefik-workshops/traefik-appliance/releases/download/v0.1.0-alpha.4/traefik-appliance-0.1.0-alpha.4-x86_64.qcow2"
    sha256 = "<sha256 of the qcow2, from SHA256SUMS of the release>"
  }
  vm_count        = 2
  cluster_ext_id  = "<extId of the AHV cluster>"
  subnet_ext_id   = local.subnet_ext_id
  category_ext_id = module.lb.category_ext_id
  cloud_config    = file("${path.module}/cloud-config.yaml")
}

output "vip" {
  value = module.lb.vip
}

output "vms" {
  value = module.appliance.vms
}
