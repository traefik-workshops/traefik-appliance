# The VMs of a set, their category, their user-data and their anti-affinity.
# Plan only, with a mock of the nutanix provider.

mock_provider "nutanix" {}

override_data {
  target = data.nutanix_subnet_v2.subnet
  values = { vpc_reference = "00000000-0000-0000-0000-0000000000f1" }
}

variables {
  name              = "edge-test"
  appliance_version = "v0.1.0"
  image             = { ext_id = "00000000-0000-0000-0000-0000000000aa" }
  cluster_ext_id    = "00000000-0000-0000-0000-000000000001"
  subnet_ext_id     = "00000000-0000-0000-0000-000000000003"
  category_ext_id   = "00000000-0000-0000-0000-0000000000c1"
  cloud_config      = <<-EOT
    #cloud-config
    traefik_appliance:
      version: 1
      config:
        source: git
        git:
          url: https://git.example.com/edge/configs.git
  EOT
}

run "vm_has_category_and_project" {
  command = plan

  variables {
    project_ext_id = "00000000-0000-0000-0000-0000000000d1"
  }

  assert {
    condition     = [for c in nutanix_virtual_machine_v2.vm["1"].categories : c.ext_id] == ["00000000-0000-0000-0000-0000000000c1"]
    error_message = "Each VM has the category that the session selects."
  }
  assert {
    condition     = nutanix_virtual_machine_v2.vm["1"].project[0].ext_id == "00000000-0000-0000-0000-0000000000d1"
    error_message = "Each VM is in the project."
  }
  assert {
    condition     = nutanix_virtual_machine_v2.vm["1"].cluster[0].ext_id == "00000000-0000-0000-0000-000000000001"
    error_message = "Each VM is on the cluster."
  }
}

run "no_project" {
  command = plan

  assert {
    condition     = length(nutanix_virtual_machine_v2.vm["1"].project) == 0
    error_message = "Without project_ext_id, the VM is in no project."
  }
}

run "ipam_nic" {
  command = plan

  assert {
    condition     = length(nutanix_virtual_machine_v2.vm["1"].nics) == 1
    error_message = "One NIC only."
  }
  assert {
    condition     = nutanix_virtual_machine_v2.vm["1"].nics[0].backing_info[0].is_connected == true
    error_message = "The NIC is connected: without it, the VM boots with its NIC unplugged."
  }
  assert {
    condition     = nutanix_virtual_machine_v2.vm["1"].nics[0].network_info[0].subnet[0].ext_id == "00000000-0000-0000-0000-000000000003"
    error_message = "The NIC is on the subnet."
  }
  assert {
    condition     = nutanix_virtual_machine_v2.vm["1"].nics[0].network_info[0].ipv4_config[0].should_assign_ip == true
    error_message = "The IPAM of the subnet assigns the address."
  }
  assert {
    condition     = length(nutanix_virtual_machine_v2.vm["1"].nics[0].network_info[0].ipv4_config[0].ip_address) == 0
    error_message = "The module gives no static address."
  }
}

run "size_defaults" {
  command = plan

  assert {
    condition     = nutanix_virtual_machine_v2.vm["1"].num_sockets == 2 && nutanix_virtual_machine_v2.vm["1"].num_cores_per_socket == 1
    error_message = "A VM has 2 vCPUs by default."
  }
  assert {
    condition     = nutanix_virtual_machine_v2.vm["1"].memory_size_bytes == 2 * 1024 * 1024 * 1024
    error_message = "A VM has 2 GiB of memory by default."
  }
  assert {
    condition     = nutanix_virtual_machine_v2.vm["1"].disks[0].backing_info[0].vm_disk[0].disk_size_bytes == 20 * 1024 * 1024 * 1024
    error_message = "A VM has a disk of 20 GiB by default."
  }
  assert {
    condition     = nutanix_virtual_machine_v2.vm["1"].power_state == "ON"
    error_message = "A VM starts."
  }
}

run "size_given" {
  command = plan

  variables {
    vm = { vcpus = 4, memory_mib = 8192, disk_size_gib = 40 }
  }

  assert {
    condition     = nutanix_virtual_machine_v2.vm["1"].num_sockets == 4 && nutanix_virtual_machine_v2.vm["1"].memory_size_bytes == 8192 * 1024 * 1024 && nutanix_virtual_machine_v2.vm["1"].disks[0].backing_info[0].vm_disk[0].disk_size_bytes == 40 * 1024 * 1024 * 1024
    error_message = "vm sets the size of each VM."
  }
}

run "names" {
  command = plan

  assert {
    condition     = length(nutanix_virtual_machine_v2.vm) == 2
    error_message = "A set has 2 VMs by default."
  }
  assert {
    condition     = can(regex("^edge-test-[0-9a-f]{8}-1$", nutanix_virtual_machine_v2.vm["1"].name)) && can(regex("^edge-test-[0-9a-f]{8}-2$", nutanix_virtual_machine_v2.vm["2"].name))
    error_message = "A VM is named <name>-<generation>-<number>."
  }
  assert {
    condition     = nutanix_virtual_machine_v2.vm["1"].name == "edge-test-${output.generation}-1"
    error_message = "The VM name carries the generation of the set."
  }
}

run "vm_count" {
  command = plan

  variables {
    vm_count = 3
  }

  assert {
    condition     = keys(nutanix_virtual_machine_v2.vm) == ["1", "2", "3"]
    error_message = "vm_count sets the number of VMs."
  }
}

run "vm_count_zero_refused" {
  command = plan

  variables {
    vm_count = 0
  }

  expect_failures = [var.vm_count]
}

run "hostname_added" {
  command = plan

  assert {
    condition     = startswith(base64decode(nutanix_virtual_machine_v2.vm["1"].guest_customization[0].config[0].cloud_init[0].cloud_init_script[0].user_data[0].value), "#cloud-config\n")
    error_message = "The user-data is a #cloud-config document."
  }
  assert {
    condition     = yamldecode(base64decode(nutanix_virtual_machine_v2.vm["1"].guest_customization[0].config[0].cloud_init[0].cloud_init_script[0].user_data[0].value)).hostname == nutanix_virtual_machine_v2.vm["1"].name
    error_message = "Without a hostname in cloud_config, each VM gets its VM name as host name."
  }
  assert {
    condition     = yamldecode(base64decode(nutanix_virtual_machine_v2.vm["1"].guest_customization[0].config[0].cloud_init[0].cloud_init_script[0].user_data[0].value)).traefik_appliance == yamldecode(var.cloud_config).traefik_appliance
    error_message = "The module keeps the parameters of the operator."
  }
}

run "hostname_of_the_operator_kept" {
  command = plan

  variables {
    cloud_config = "#cloud-config\nhostname: edge\ntraefik_appliance:\n  version: 1\n"
  }

  assert {
    condition     = nutanix_virtual_machine_v2.vm["1"].guest_customization[0].config[0].cloud_init[0].cloud_init_script[0].user_data[0].value == base64encode(var.cloud_config)
    error_message = "With a hostname in cloud_config, the VM gets cloud_config as it is."
  }
}

run "user_data_at_the_limit" {
  command = plan

  # 24000 bytes are 32000 characters in base64.
  variables {
    cloud_config = "#cloud-config\nhostname: edge\nx: ${replace(format("%023967d", 0), "0", "a")}\n"
  }

  assert {
    condition     = length(nutanix_virtual_machine_v2.vm["1"].guest_customization[0].config[0].cloud_init[0].cloud_init_script[0].user_data[0].value) == 32000
    error_message = "A user-data of 32000 characters in base64 is accepted."
  }
}

run "user_data_too_long" {
  command = plan

  # 24001 bytes are 32004 characters in base64.
  variables {
    cloud_config = "#cloud-config\nhostname: edge\nx: ${replace(format("%023968d", 0), "0", "a")}\n"
  }

  expect_failures = [nutanix_virtual_machine_v2.vm]
}

run "cloud_config_needs_the_header" {
  command = plan

  variables {
    cloud_config = "traefik_appliance:\n  version: 1\n"
  }

  expect_failures = [var.cloud_config]
}

run "cloud_config_must_be_yaml" {
  command = plan

  variables {
    cloud_config = "#cloud-config\nkey: [unclosed\n"
  }

  expect_failures = [var.cloud_config]
}

run "shutdown_timeout_default" {
  command = plan

  assert {
    condition     = local.shutdown_timeout_s == 30
    error_message = "Without traefik_appliance.traefik.shutdown_timeout, the module uses 30 s."
  }
}

run "shutdown_timeout_parsed" {
  command = plan

  variables {
    cloud_config = "#cloud-config\ntraefik_appliance:\n  version: 1\n  traefik:\n    shutdown_timeout: 2m\n"
  }

  assert {
    condition     = local.shutdown_timeout_s == 120
    error_message = "2m is 120 s."
  }
}

run "shutdown_timeout_milliseconds_round_up" {
  command = plan

  variables {
    cloud_config = "#cloud-config\ntraefik_appliance:\n  version: 1\n  traefik:\n    shutdown_timeout: 1500ms\n"
  }

  assert {
    condition     = local.shutdown_timeout_s == 2
    error_message = "1500ms is rounded up to 2 s."
  }
}

run "shutdown_timeout_invalid_refused" {
  command = plan

  variables {
    cloud_config = "#cloud-config\ntraefik_appliance:\n  version: 1\n  traefik:\n    shutdown_timeout: 30 seconds\n"
  }

  expect_failures = [var.cloud_config]
}

run "anti_affinity" {
  command = plan

  assert {
    condition     = nutanix_vm_anti_affinity_policy_v2.set[0].categories == toset(["00000000-0000-0000-0000-0000000000c1"])
    error_message = "The anti-affinity policy spreads the VMs of the category."
  }
}

run "no_anti_affinity" {
  command = plan

  variables {
    anti_affinity = false
  }

  assert {
    condition     = length(nutanix_vm_anti_affinity_policy_v2.set) == 0
    error_message = "anti_affinity = false creates no policy."
  }
}

run "latest_refused_without_allow_latest" {
  command = plan

  variables {
    appliance_version = "latest"
  }

  expect_failures = [terraform_data.generation, check.pinned_version]
}

run "latest_with_allow_latest_warns" {
  command = plan

  variables {
    appliance_version = "latest"
    allow_latest      = true
  }

  expect_failures = [check.pinned_version]
}

run "version_must_be_a_tag" {
  command = plan

  variables {
    appliance_version = "v0.1.0; rm"
  }

  expect_failures = [var.appliance_version]
}

run "outputs" {
  command = plan

  assert {
    condition     = output.appliance_version == "v0.1.0"
    error_message = "The output gives the version."
  }
  assert {
    condition     = output.image_ext_id == "00000000-0000-0000-0000-0000000000aa"
    error_message = "The output gives the image."
  }
  assert {
    condition     = can(regex("^[0-9a-f]{8}$", output.generation))
    error_message = "The generation is 8 hex characters."
  }
  assert {
    condition     = keys(output.vms) == ["1", "2"] && output.vms["1"].name == nutanix_virtual_machine_v2.vm["1"].name
    error_message = "The output gives each VM."
  }
}

run "vm_names_match_the_pattern" {
  command = plan

  variables {
    vm_count = 3
  }

  assert {
    condition     = local.vm_name_pattern == "^edge-test-[0-9a-f]{8}-[0-9]+$"
    error_message = "The pattern of the VM names is <name>-<generation>-<number>."
  }
  assert {
    condition     = alltrue([for vm_name in values(local.vm_names) : can(regex(local.vm_name_pattern, vm_name))])
    error_message = "Each VM name of the set matches the pattern."
  }
  assert {
    condition     = !can(regex(local.vm_name_pattern, "edge-test-dr-0a1b2c3d-1"))
    error_message = "A VM of the set edge-test-dr is not a VM of the set edge-test."
  }
}
