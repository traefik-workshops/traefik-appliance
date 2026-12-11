# OpenTofu runs no destroy-time step for a deposed object, so the drain of the
# old VMs is a create-time step that each change of the VMs runs again. See
# notes/2026-12-10-nutanix-appliance.md.

locals {
  drain = {
    stop_margin_s = 60
  }
}

resource "terraform_data" "drain" {
  triggers_replace = { for key, vm in nutanix_virtual_machine_v2.vm : key => vm.id }

  input = {
    DRAIN_KEEP         = jsonencode([for vm in nutanix_virtual_machine_v2.vm : vm.id])
    DRAIN_CATEGORY     = var.category_ext_id
    DRAIN_VPC          = data.nutanix_subnet_v2.subnet.vpc_reference
    DRAIN_NAME_PREFIX  = "${var.name}-"
    DRAIN_NAME_PATTERN = local.vm_name_pattern
    DRAIN_MIN_HEALTHY  = tostring(var.vm_count)
    DRAIN_DELAY        = tostring(var.drain_delay)
    DRAIN_STOP_TIMEOUT = tostring(local.shutdown_timeout_s + local.drain.stop_margin_s)
  }

  depends_on = [terraform_data.health_wait]

  lifecycle {
    create_before_destroy = true
  }

  # The credentials come from the NUTANIX_* variables of the runner.
  provisioner "local-exec" {
    command     = "bash ${path.module}/scripts/drain.sh"
    environment = self.input
  }
}
