# The VMs of the set. A new generation replaces all VMs, new VMs first. The load
# balancer session finds the VMs by their category.

locals {
  cloud = yamldecode(var.cloud_config)

  shutdown_timeout   = regex("^([0-9]+)(ms|s|m|h)$", tostring(try(local.cloud.traefik_appliance.traefik.shutdown_timeout, "30s")))
  shutdown_amount    = tonumber(local.shutdown_timeout[0])
  shutdown_timeout_s = nonsensitive(ceil({ ms = local.shutdown_amount / 1000, s = local.shutdown_amount, m = local.shutdown_amount * 60, h = local.shutdown_amount * 3600 }[local.shutdown_timeout[1]]))

  # The VMs read cloud_config at the first boot only, so a change of an input
  # below reaches the set only as a new generation. The checksum identifies the
  # image, not its URL or its extId.
  generation = nonsensitive(substr(sha256(jsonencode({
    version           = var.appliance_version
    image             = var.image.sha256 != null ? lower(var.image.sha256) : var.image.ext_id
    cloud_config      = var.cloud_config
    config_generation = var.config_generation
    cluster           = var.cluster_ext_id
    project           = var.project_ext_id
    subnet            = var.subnet_ext_id
    category          = var.category_ext_id
    vm                = var.vm
    # A VM added to a set would serve a newer static file than its peers.
    vm_count = var.vm_count
  })), 0, 8))

  vm_names = { for i in range(var.vm_count) : tostring(i + 1) => "${var.name}-${local.generation}-${i + 1}" }
  # The scripts find the VMs of the set by this pattern. A prefix is not enough:
  # "edge-" is also the prefix of the VMs of the set "edge-dr".
  vm_name_pattern = "^${var.name}-[0-9a-f]{8}-[0-9]+$"

  # The VMs share one cloud_config, and X-Appliance-Node shows the host name. So
  # each VM gets its VM name, unless the operator sets a host name.
  has_hostname = try(local.cloud.hostname, null) != null
  user_data = { for key, vm_name in local.vm_names : key => (
    local.has_hostname ? var.cloud_config : "${trimsuffix(var.cloud_config, "\n")}\nhostname: ${vm_name}\n"
  ) }

  # AHV refuses a user-data longer than this, in base64.
  user_data_limit = 32000
}

resource "terraform_data" "generation" {
  triggers_replace = local.generation

  lifecycle {
    precondition {
      condition     = var.appliance_version != "latest" || var.allow_latest
      error_message = "appliance_version = latest needs allow_latest = true."
    }
  }
}

check "pinned_version" {
  assert {
    condition     = var.appliance_version != "latest"
    error_message = "appliance_version is latest: the version of the set is not pinned. Give a release tag."
  }
}

resource "nutanix_virtual_machine_v2" "vm" {
  for_each = local.vm_names

  name                 = each.value
  description          = "Traefik appliance ${var.appliance_version}, set ${var.name}, generation ${local.generation}, managed by OpenTofu"
  num_sockets          = var.vm.vcpus
  num_cores_per_socket = 1
  memory_size_bytes    = var.vm.memory_mib * 1024 * 1024
  power_state          = "ON"

  cluster {
    ext_id = var.cluster_ext_id
  }

  dynamic "project" {
    for_each = var.project_ext_id == null ? [] : [var.project_ext_id]
    content {
      ext_id = project.value
    }
  }

  categories {
    ext_id = var.category_ext_id
  }

  disks {
    disk_address {
      bus_type = "SCSI"
      index    = 0
    }
    backing_info {
      vm_disk {
        disk_size_bytes = var.vm.disk_size_gib * 1024 * 1024 * 1024
        data_source {
          reference {
            image_reference {
              image_ext_id = local.image_ext_id
            }
          }
        }
      }
    }
  }

  nics {
    backing_info {
      # Without it, the provider sends false: the VM boots with its NIC unplugged.
      is_connected = true
    }
    network_info {
      nic_type = "NORMAL_NIC"
      subnet {
        ext_id = var.subnet_ext_id
      }
      ipv4_config {
        should_assign_ip = true
      }
    }
  }

  # The appliance writes its identity and parameter errors to the serial console.
  serial_ports {
    index        = 0
    is_connected = true
  }

  guest_customization {
    config {
      cloud_init {
        cloud_init_script {
          user_data {
            value = base64encode(local.user_data[each.key])
          }
        }
      }
    }
  }

  lifecycle {
    create_before_destroy = true
    replace_triggered_by  = [terraform_data.generation]
    # These reach a VM only through a new generation. Prism Central reports
    # should_assign_ip = false after the IPAM gave the address, and adds the
    # CD-ROM of the guest customization after the creation.
    ignore_changes = [guest_customization, disks, nics, cd_roms, serial_ports]

    precondition {
      condition     = nonsensitive(length(base64encode(local.user_data[each.key]))) <= local.user_data_limit
      error_message = "The user-data of ${each.value} is longer than ${local.user_data_limit} characters in base64, and AHV refuses it. Make cloud_config smaller."
    }
  }
}

resource "nutanix_vm_anti_affinity_policy_v2" "set" {
  count = var.anti_affinity ? 1 : 0

  name        = var.name
  description = "Spreads the Traefik appliances of the set ${var.name} over the hosts."
  categories  = [var.category_ext_id]
}
