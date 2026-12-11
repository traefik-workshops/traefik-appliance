# The category and the load balancer session. Plan only: the script does not run.

mock_provider "nutanix" {}

override_resource {
  target = nutanix_category_v2.set
  values = {
    id     = "00000000-0000-0000-0000-0000000000c1"
    ext_id = "00000000-0000-0000-0000-0000000000c1"
  }
}

variables {
  name       = "edge-test"
  vpc_ext_id = "00000000-0000-0000-0000-0000000000f1"
  vip = {
    subnet_ext_id = "00000000-0000-0000-0000-000000000003"
    address       = "192.0.2.20"
  }
  ports = [{ port = 443 }]
}

run "category" {
  command = plan

  assert {
    condition     = nutanix_category_v2.set.key == "TraefikAppliance" && nutanix_category_v2.set.value == "edge-test"
    error_message = "The category is TraefikAppliance=<name>."
  }
  assert {
    condition     = output.category == { key = "TraefikAppliance", value = "edge-test" }
    error_message = "The output gives the key and the value of the category."
  }
  assert {
    condition     = output.category_ext_id == "00000000-0000-0000-0000-0000000000c1"
    error_message = "The output gives the category for the appliance module."
  }
}

run "spec" {
  command = plan

  assert {
    condition     = jsondecode(terraform_data.session.input.LB_SPEC).name == "edge-test"
    error_message = "The session has the name of the set."
  }
  assert {
    condition     = output.session_name == "edge-test"
    error_message = "The output gives the name of the session."
  }
  assert {
    condition     = jsondecode(terraform_data.session.input.LB_SPEC).description != ""
    error_message = "The API refuses a session without description."
  }
  assert {
    condition     = jsondecode(terraform_data.session.input.LB_SPEC).algorithm == "FIVE_TUPLE_HASH" && jsondecode(terraform_data.session.input.LB_SPEC).vpcReference == "00000000-0000-0000-0000-0000000000f1"
    error_message = "The session is in the VPC, with the five-tuple hash."
  }
  assert {
    condition     = jsondecode(terraform_data.session.input.LB_SPEC).listener.virtualIP == { subnetReference = "00000000-0000-0000-0000-000000000003", assignmentType = "STATIC", ipAddress = { ipv4 = { value = "192.0.2.20" } } }
    error_message = "The VIP is static, on the given subnet."
  }
  assert {
    condition     = jsondecode(terraform_data.session.input.LB_SPEC).listener.protocol == "TCP"
    error_message = "The protocol is TCP by default."
  }
  assert {
    condition     = jsondecode(terraform_data.session.input.LB_SPEC).listener.portRanges == [{ startPort = 443, endPort = 443 }]
    error_message = "The listener serves the port."
  }
  assert {
    condition     = jsondecode(terraform_data.session.input.LB_SPEC).targetsConfig.categoryTargets == [{ matchAll = [{ scope = "VM", extId = "00000000-0000-0000-0000-0000000000c1" }], port = 443 }]
    error_message = "The targets are the VMs of the category, on the same port."
  }
  assert {
    condition     = jsondecode(terraform_data.session.input.LB_SPEC).healthCheckConfig == { intervalSecs = 5, timeoutSecs = 2, successThreshold = 3, failureThreshold = 3 }
    error_message = "The health check has the defaults of the design: 5 s, 2 s, 3 successes, 3 failures."
  }
  assert {
    condition     = output.health == { interval = 5, timeout = 2, healthy_threshold = 3, unhealthy_threshold = 3 }
    error_message = "The output gives the health check."
  }
  assert {
    condition     = output.vip == "192.0.2.20"
    error_message = "The output gives the VIP for the DNS."
  }
}

run "two_ports" {
  command = plan

  variables {
    ports = [{ port = 443 }, { port = 80 }]
  }

  assert {
    condition     = jsondecode(terraform_data.session.input.LB_SPEC).listener.portRanges == [{ startPort = 443, endPort = 443 }, { startPort = 80, endPort = 80 }]
    error_message = "The listener serves each port."
  }
  assert {
    condition     = [for t in jsondecode(terraform_data.session.input.LB_SPEC).targetsConfig.categoryTargets : t.port] == [443, 80]
    error_message = "Each port has a category target on the same port."
  }
}

run "udp" {
  command = plan

  variables {
    ports = [{ protocol = "UDP", port = 443 }]
  }

  assert {
    condition     = jsondecode(terraform_data.session.input.LB_SPEC).listener.protocol == "UDP"
    error_message = "The protocol of the ports is the protocol of the listener."
  }
}

run "mixed_protocols_refused" {
  command = plan

  variables {
    ports = [{ port = 443 }, { protocol = "UDP", port = 443 }]
  }

  expect_failures = [var.ports]
}

run "duplicate_ports_refused" {
  command = plan

  variables {
    ports = [{ port = 443 }, { port = 443 }]
  }

  expect_failures = [var.ports]
}

run "no_port_refused" {
  command = plan

  variables {
    ports = []
  }

  expect_failures = [var.ports]
}

run "port_out_of_range_refused" {
  command = plan

  variables {
    ports = [{ port = 70000 }]
  }

  expect_failures = [var.ports]
}

run "health" {
  command = plan

  variables {
    health = { interval = 2, unhealthy_threshold = 1 }
  }

  assert {
    condition     = jsondecode(terraform_data.session.input.LB_SPEC).healthCheckConfig == { intervalSecs = 2, timeoutSecs = 2, successThreshold = 3, failureThreshold = 1 }
    error_message = "health sets the checks of the session."
  }
}

run "vip_must_be_an_address" {
  command = plan

  variables {
    vip = { subnet_ext_id = "00000000-0000-0000-0000-000000000003", address = "vip.example.com" }
  }

  expect_failures = [var.vip]
}
