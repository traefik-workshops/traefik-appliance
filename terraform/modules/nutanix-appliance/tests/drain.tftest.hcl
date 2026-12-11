# The drain of the old VMs: what the drain resource gives drain.sh. Plan only:
# the script does not run.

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
  cloud_config      = "#cloud-config\ntraefik_appliance:\n  version: 1\n"
}

run "drain_inputs" {
  command = plan

  variables {
    vm_count = 3
  }

  assert {
    condition     = keys(terraform_data.drain.triggers_replace) == keys(nutanix_virtual_machine_v2.vm)
    error_message = "A change of any VM runs the drain again."
  }
  assert {
    condition     = terraform_data.drain.input.DRAIN_MIN_HEALTHY == "3"
    error_message = "The drain stops while fewer than vm_count VMs of the set are HEALTHY."
  }
  assert {
    condition     = terraform_data.drain.input.DRAIN_CATEGORY == "00000000-0000-0000-0000-0000000000c1"
    error_message = "The drain removes the category of the set."
  }
  assert {
    condition     = terraform_data.drain.input.DRAIN_VPC == "00000000-0000-0000-0000-0000000000f1"
    error_message = "The drain reads the sessions of the VPC of the subnet."
  }
  assert {
    condition     = terraform_data.drain.input.DRAIN_NAME_PATTERN == "^edge-test-[0-9a-f]{8}-[0-9]+$"
    error_message = "The drain refuses a member whose name is not a name of the set."
  }
  assert {
    condition     = terraform_data.drain.input.DRAIN_NAME_PREFIX == "edge-test-"
    error_message = "The drain lists the VMs whose name starts with the prefix of the set."
  }
  assert {
    condition     = terraform_data.drain.input.DRAIN_DELAY == "25"
    error_message = "The drain waits 25 s by default after the session no longer lists the old VMs."
  }
  assert {
    condition     = terraform_data.drain.input.DRAIN_STOP_TIMEOUT == "90"
    error_message = "The drain waits for the power state OFF for shutdown_timeout (30 s by default) + 60 s."
  }
}

run "keep_lists_the_vms_of_the_set" {
  command = plan

  variables {
    vm_count = 2
  }

  # A plan only: an apply would run the local-exec steps against Prism Central.
  override_resource {
    target = nutanix_virtual_machine_v2.vm
    values = {
      id = "00000000-0000-0000-0000-0000000000b1"
    }
  }

  assert {
    condition     = jsondecode(terraform_data.drain.input.DRAIN_KEEP) == [for vm in nutanix_virtual_machine_v2.vm : vm.id]
    error_message = "The drain keeps exactly the VMs of the set."
  }
  assert {
    condition     = length(jsondecode(terraform_data.drain.input.DRAIN_KEEP)) == 2
    error_message = "The drain keeps one VM for each of vm_count."
  }
}

run "drain_delay_given" {
  command = plan

  variables {
    drain_delay = 40
  }

  assert {
    condition     = terraform_data.drain.input.DRAIN_DELAY == "40"
    error_message = "drain_delay sets the wait."
  }
}

run "stop_timeout_from_shutdown_timeout" {
  command = plan

  variables {
    cloud_config = "#cloud-config\ntraefik_appliance:\n  version: 1\n  traefik:\n    shutdown_timeout: 2m\n"
  }

  assert {
    condition     = terraform_data.drain.input.DRAIN_STOP_TIMEOUT == "180"
    error_message = "The stop timeout is shutdown_timeout + 60 s."
  }
}

run "drain_delay_negative_refused" {
  command = plan

  variables {
    drain_delay = -1
  }

  expect_failures = [var.drain_delay]
}

run "drain_delay_fraction_refused" {
  command = plan

  variables {
    drain_delay = 2.5
  }

  expect_failures = [var.drain_delay]
}
