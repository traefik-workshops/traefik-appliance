# The health wait: what it gives lb-wait.sh. Plan only: the script does not run.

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

run "wait_inputs" {
  command = plan

  assert {
    condition     = terraform_data.health_wait.input.LB_CATEGORY == "00000000-0000-0000-0000-0000000000c1"
    error_message = "The wait reads the sessions that select the category."
  }
  assert {
    condition     = terraform_data.health_wait.input.LB_VPC == "00000000-0000-0000-0000-0000000000f1"
    error_message = "The wait reads the sessions of the VPC of the subnet."
  }
  assert {
    condition     = terraform_data.health_wait.input.LB_NAME_PATTERN == "^edge-test-[0-9a-f]{8}-[0-9]+$"
    error_message = "A target whose VM name does not match the names of the set is foreign."
  }
  assert {
    condition     = terraform_data.health_wait.input.LB_TIMEOUT == "900" && terraform_data.health_wait.input.LB_POLL == "10"
    error_message = "The wait reads the sessions every 10 s, for up to 900 s."
  }
}
