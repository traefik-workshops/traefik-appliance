output "category_ext_id" {
  description = "The extId of the category: the input category_ext_id of the module nutanix-appliance."
  value       = nutanix_category_v2.set.id
  # The appliances start after the session exists.
  depends_on = [terraform_data.session]
}

output "category" {
  description = "The key and the value of the category."
  value       = { key = nutanix_category_v2.set.key, value = nutanix_category_v2.set.value }
}

output "session_name" {
  description = "The name of the load balancer session."
  value       = local.spec.name
}

output "vip" {
  description = "The virtual IP address of the session."
  value       = var.vip.address
}

output "health" {
  description = "The health check of the session. Give drain_delay of nutanix-appliance a larger value than interval × unhealthy_threshold."
  value       = var.health
}
