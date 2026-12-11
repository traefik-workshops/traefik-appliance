# The nutanix provider has no resource for a load balancer session, so
# scripts/lb-session.sh calls the networking API with the NUTANIX_* variables
# of the runner.

resource "nutanix_category_v2" "set" {
  key         = "TraefikAppliance"
  value       = var.name
  description = "The appliances of the set ${var.name}: the load balancer session ${var.name} selects them."
}

locals {
  protocol = var.ports[0].protocol

  spec = {
    name         = var.name
    description  = "Traefik appliance set ${var.name}, managed by OpenTofu"
    type         = "NETWORK_LOAD_BALANCER"
    vpcReference = var.vpc_ext_id
    algorithm    = "FIVE_TUPLE_HASH"
    listener = {
      protocol   = local.protocol
      portRanges = [for p in var.ports : { startPort = p.port, endPort = p.port }]
      virtualIP = {
        subnetReference = var.vip.subnet_ext_id
        assignmentType  = "STATIC"
        ipAddress       = { ipv4 = { value = var.vip.address } }
      }
    }
    targetsConfig = {
      categoryTargets = [for p in var.ports : {
        matchAll = [{ scope = "VM", extId = nutanix_category_v2.set.id }]
        port     = p.port
      }]
    }
    healthCheckConfig = {
      intervalSecs     = var.health.interval
      timeoutSecs      = var.health.timeout
      successThreshold = var.health.healthy_threshold
      failureThreshold = var.health.unhealthy_threshold
    }
  }
}

# A change of the spec replaces the session. The VIP cannot exist twice, so the
# create step deletes the old session first, and the destroy step deletes only a
# session that still has its own spec. The VIP is down during the change.
resource "terraform_data" "session" {
  triggers_replace = local.spec

  input = {
    LB_NAME = local.spec.name
    LB_SPEC = jsonencode(local.spec)
    SCRIPT  = "${path.module}/scripts/lb-session.sh"
  }

  provisioner "local-exec" {
    command     = "bash ${self.input.SCRIPT} create"
    environment = { LB_NAME = self.input.LB_NAME, LB_SPEC = self.input.LB_SPEC }
  }

  provisioner "local-exec" {
    when        = destroy
    command     = "bash ${self.input.SCRIPT} delete"
    environment = { LB_NAME = self.input.LB_NAME, LB_SPEC = self.input.LB_SPEC }
  }
}
