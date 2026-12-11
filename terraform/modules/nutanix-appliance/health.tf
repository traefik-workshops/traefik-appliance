# The apply waits, by reading the load balancer sessions, until the new VMs are
# HEALTHY. The old VMs go only after this resource, so a failed wait leaves them
# in service.

data "nutanix_subnet_v2" "subnet" {
  ext_id = var.subnet_ext_id

  lifecycle {
    postcondition {
      condition     = try(self.vpc_reference, null) != null && try(self.vpc_reference, "") != ""
      error_message = "The subnet is not in a VPC. A Flow load balancer session needs an overlay subnet of a VPC."
    }
  }
}

locals {
  health_wait = {
    timeout_s = 900
    poll_s    = 10
  }
}

resource "terraform_data" "health_wait" {
  triggers_replace = { for key, vm in nutanix_virtual_machine_v2.vm : key => vm.nics[0].ext_id }

  input = {
    LB_CATEGORY     = var.category_ext_id
    LB_VPC          = data.nutanix_subnet_v2.subnet.vpc_reference
    LB_NICS         = jsonencode([for vm in nutanix_virtual_machine_v2.vm : vm.nics[0].ext_id])
    LB_NAME_PATTERN = local.vm_name_pattern
    LB_TIMEOUT      = tostring(local.health_wait.timeout_s)
    LB_POLL         = tostring(local.health_wait.poll_s)
  }

  # The credentials come from the NUTANIX_* variables of the runner.
  provisioner "local-exec" {
    command     = "bash ${path.module}/scripts/lb-wait.sh"
    environment = self.input
  }
}
