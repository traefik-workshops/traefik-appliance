output "vip" {
  description = "The virtual IP address of the session."
  value       = module.lb.vip
}

output "session_name" {
  description = "The name of the load balancer session."
  value       = module.lb.session_name
}

output "category" {
  description = "The key and the value of the category of the set."
  value       = module.lb.category
}

output "appliance_version" {
  description = "The appliance version of the set."
  value       = module.appliance.appliance_version
}

output "image_ext_id" {
  description = "The extId of the image of the VMs."
  value       = module.appliance.image_ext_id
}

output "generation" {
  description = "The generation of the set."
  value       = module.appliance.generation
}

output "vms" {
  description = "For each VM: name, extId, the extId of the NIC, and the address."
  value       = module.appliance.vms
}
