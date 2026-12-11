# The example wires the two modules together. Plan only, with a mock provider:
# an apply would run the scripts against Prism Central.

mock_provider "nutanix" {}

override_data {
  target = data.nutanix_subnet_v2.appliance
  values = { vpc_reference = "00000000-0000-0000-0000-0000000000f1" }
}

override_data {
  target = module.appliance.data.nutanix_subnet_v2.subnet
  values = { vpc_reference = "00000000-0000-0000-0000-0000000000f1" }
}

override_resource {
  target = module.lb.nutanix_category_v2.set
  values = { id = "00000000-0000-0000-0000-0000000000c1" }
}

variables {
  appliance_version = "v0.1.0"
  image             = { ext_id = "00000000-0000-0000-0000-0000000000aa" }
  cluster_ext_id    = "00000000-0000-0000-0000-000000000001"
  subnet_ext_id     = "00000000-0000-0000-0000-000000000003"
  vip               = { subnet_ext_id = "00000000-0000-0000-0000-000000000004", address = "192.0.2.10" }
  # The plan checks the example document against the rules of the module.
  cloud_config_file = "cloud-config.example.yaml"
}

run "example_plan" {
  command = plan

  assert {
    condition     = output.session_name == "edge"
    error_message = "The session has the name of the set."
  }
  assert {
    condition     = output.vip == "192.0.2.10"
    error_message = "The example gives the VIP."
  }
  assert {
    condition     = output.category == { key = "TraefikAppliance", value = "edge" }
    error_message = "The category of the set is TraefikAppliance=edge."
  }
  assert {
    condition     = output.image_ext_id == "00000000-0000-0000-0000-0000000000aa"
    error_message = "The appliances use the image of the input."
  }
  assert {
    condition     = keys(output.vms) == ["1", "2"]
    error_message = "The example deploys vm_count VMs."
  }
}
