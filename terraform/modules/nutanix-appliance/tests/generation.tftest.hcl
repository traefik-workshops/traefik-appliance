# What makes a new generation of appliances, and what does not. A new
# generation replaces all VMs of the set.

mock_provider "nutanix" {}

run "generation_stable_for_same_inputs" {
  command = plan
  module { source = "./tests/helpers/generations" }

  assert {
    condition     = output.same_generation
    error_message = "The same inputs keep the generation: a second apply changes nothing."
  }
}

run "generation_changes_with_config_generation" {
  command = plan
  module { source = "./tests/helpers/generations" }
  variables {
    b = { config_generation = "static-1" }
  }

  assert {
    condition     = !output.same_generation
    error_message = "A new config_generation replaces the set with the same version."
  }
}

run "generation_changes_with_version" {
  command = plan
  module { source = "./tests/helpers/generations" }
  variables {
    b = { appliance_version = "v0.2.0" }
  }

  assert {
    condition     = !output.same_generation
    error_message = "A new version replaces the set."
  }
}

run "generation_changes_with_image_checksum" {
  command = plan
  module { source = "./tests/helpers/generations" }
  variables {
    b = { image = { url = "https://releases.example.com/a.qcow2", sha256 = "0000000000000000000000000000000000000000000000000000000000000001" } }
  }

  assert {
    condition     = !output.same_generation
    error_message = "Another image replaces the set."
  }
}

run "generation_stable_when_only_the_image_url_changes" {
  command = plan
  module { source = "./tests/helpers/generations" }
  variables {
    b = { image = { url = "https://mirror.example.com/a.qcow2", sha256 = "c514a6426c1d6fc2b4a149a0f1d1200956e8488f5f0702629eb722eb99e4f4bf" } }
  }

  assert {
    condition     = output.same_generation
    error_message = "The checksum identifies the image: a mirror of the same file keeps the set."
  }
}

run "generation_changes_with_cloud_config" {
  command = plan
  module { source = "./tests/helpers/generations" }
  variables {
    b = { cloud_config = "#cloud-config\ntraefik_appliance:\n  version: 1\n  ntp: [ntp.example.com]\n" }
  }

  assert {
    condition     = !output.same_generation
    error_message = "The VM reads its parameters at the first boot only: new parameters replace the set."
  }
}

run "generation_changes_with_placement" {
  command = plan
  module { source = "./tests/helpers/generations" }
  variables {
    b = { subnet_ext_id = "00000000-0000-0000-0000-000000000004" }
  }

  assert {
    condition     = !output.same_generation
    error_message = "A new subnet replaces the set."
  }
}

run "generation_changes_with_vm_count" {
  command = plan
  module { source = "./tests/helpers/generations" }
  variables {
    b = { vm_count = 3 }
  }

  assert {
    condition     = !output.same_generation
    error_message = "A new number of VMs replaces the set: the old and the new VMs never serve behind one VIP with two static files."
  }
}
