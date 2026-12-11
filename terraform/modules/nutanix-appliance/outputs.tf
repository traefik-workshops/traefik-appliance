output "appliance_version" {
  description = "The appliance version of the set."
  value       = var.appliance_version
}

output "image_ext_id" {
  description = "The extId of the image of the VMs."
  value       = local.image_ext_id
}

output "generation" {
  description = "The generation of the set: 8 hexadecimal characters of the hash of its inputs. The VM names carry it."
  value       = local.generation
}

output "vms" {
  description = "The VMs: name, extId, the extId of the NIC, and the address that the IPAM gave."
  value = { for key, vm in nutanix_virtual_machine_v2.vm : key => {
    name       = vm.name
    ext_id     = vm.id
    nic_ext_id = vm.nics[0].ext_id
    address    = try(vm.nics[0].network_info[0].ipv4_config[0].ip_address[0].value, vm.nics[0].network_info[0].ipv4_info[0].learned_ip_addresses[0].value, null)
  } }
}
