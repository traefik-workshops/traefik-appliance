# Plans the module twice, with two sets of inputs, so that one plan compares
# their generations: OpenTofu does not keep the outputs of a plan run for later
# runs.
terraform {
  required_providers {
    nutanix = { source = "nutanix/nutanix" }
  }
}

variable "a" {
  type = object({
    appliance_version = optional(string, "v0.1.0")
    image             = optional(object({ ext_id = optional(string), url = optional(string), sha256 = optional(string) }), { url = "https://releases.example.com/a.qcow2", sha256 = "c514a6426c1d6fc2b4a149a0f1d1200956e8488f5f0702629eb722eb99e4f4bf" })
    cloud_config      = optional(string, "#cloud-config\ntraefik_appliance:\n  version: 1\n")
    config_generation = optional(string, "")
    vm_count          = optional(number, 2)
    subnet_ext_id     = optional(string, "00000000-0000-0000-0000-000000000003")
  })
  default = {}
}

variable "b" {
  type = object({
    appliance_version = optional(string, "v0.1.0")
    image             = optional(object({ ext_id = optional(string), url = optional(string), sha256 = optional(string) }), { url = "https://releases.example.com/a.qcow2", sha256 = "c514a6426c1d6fc2b4a149a0f1d1200956e8488f5f0702629eb722eb99e4f4bf" })
    cloud_config      = optional(string, "#cloud-config\ntraefik_appliance:\n  version: 1\n")
    config_generation = optional(string, "")
    vm_count          = optional(number, 2)
    subnet_ext_id     = optional(string, "00000000-0000-0000-0000-000000000003")
  })
  default = {}
}

module "a" {
  source            = "../../.."
  name              = "edge-test"
  cluster_ext_id    = "00000000-0000-0000-0000-000000000001"
  category_ext_id   = "00000000-0000-0000-0000-0000000000c1"
  appliance_version = var.a.appliance_version
  image             = var.a.image
  cloud_config      = var.a.cloud_config
  config_generation = var.a.config_generation
  vm_count          = var.a.vm_count
  subnet_ext_id     = var.a.subnet_ext_id
}

module "b" {
  source            = "../../.."
  name              = "edge-test"
  cluster_ext_id    = "00000000-0000-0000-0000-000000000001"
  category_ext_id   = "00000000-0000-0000-0000-0000000000c1"
  appliance_version = var.b.appliance_version
  image             = var.b.image
  cloud_config      = var.b.cloud_config
  config_generation = var.b.config_generation
  vm_count          = var.b.vm_count
  subnet_ext_id     = var.b.subnet_ext_id
}

output "same_generation" {
  value = module.a.generation == module.b.generation
}
