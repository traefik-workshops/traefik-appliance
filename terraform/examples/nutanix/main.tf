data "nutanix_subnet_v2" "appliance" {
  ext_id = var.subnet_ext_id
}

module "lb" {
  source = "../../modules/nutanix-flow-lb"

  name       = var.name
  vpc_ext_id = data.nutanix_subnet_v2.appliance.vpc_reference
  vip        = var.vip
  ports      = var.ports
}

module "appliance" {
  source = "../../modules/nutanix-appliance"

  name              = var.name
  appliance_version = var.appliance_version
  image             = var.image
  vm_count          = var.vm_count
  cluster_ext_id    = var.cluster_ext_id
  project_ext_id    = var.project_ext_id
  subnet_ext_id     = var.subnet_ext_id
  category_ext_id   = module.lb.category_ext_id
  cloud_config      = file(var.cloud_config_file)
  config_generation = var.config_generation
  drain_delay       = var.drain_delay
}
