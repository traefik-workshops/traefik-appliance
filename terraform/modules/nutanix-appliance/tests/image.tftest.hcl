# The appliance image: an image that exists in Prism Central, an image with the
# same name and checksum, or a new upload. Plan only, with a mock provider.

mock_provider "nutanix" {}

override_data {
  target = data.nutanix_subnet_v2.subnet
  values = { vpc_reference = "00000000-0000-0000-0000-0000000000f1" }
}

variables {
  name              = "edge-test"
  appliance_version = "v0.1.0"
  image = {
    url    = "https://releases.example.com/traefik-appliance-v0.1.0-x86_64.qcow2"
    sha256 = "c514a6426c1d6fc2b4a149a0f1d1200956e8488f5f0702629eb722eb99e4f4bf"
  }
  cluster_ext_id  = "00000000-0000-0000-0000-000000000001"
  project_ext_id  = "00000000-0000-0000-0000-0000000000d1"
  subnet_ext_id   = "00000000-0000-0000-0000-000000000003"
  category_ext_id = "00000000-0000-0000-0000-0000000000c1"
  cloud_config    = "#cloud-config\ntraefik_appliance:\n  version: 1\n"
}

run "ext_id_given" {
  command = plan

  variables {
    image = { ext_id = "00000000-0000-0000-0000-0000000000aa" }
  }

  assert {
    condition     = length(data.nutanix_images_v2.same_name) == 0 && length(nutanix_images_v2.appliance) == 0
    error_message = "A given image needs no lookup and no upload."
  }
  assert {
    condition     = nutanix_virtual_machine_v2.vm["1"].disks[0].backing_info[0].vm_disk[0].data_source[0].reference[0].image_reference[0].image_ext_id == "00000000-0000-0000-0000-0000000000aa"
    error_message = "The disk comes from the given image."
  }
  assert {
    condition     = output.image_ext_id == "00000000-0000-0000-0000-0000000000aa"
    error_message = "The output gives the image."
  }
}

run "image_created_when_none_exists" {
  command = plan

  assert {
    condition     = data.nutanix_images_v2.same_name[0].filter == "name eq 'traefik-appliance-v0.1.0'"
    error_message = "The lookup reads the images with the name of the version."
  }
  assert {
    condition     = length(nutanix_images_v2.appliance) == 1
    error_message = "Without an image of the same name and checksum, the module uploads one."
  }
  assert {
    condition     = one(values(nutanix_images_v2.appliance)).name == "traefik-appliance-v0.1.0"
    error_message = "The image is named after the version."
  }
  assert {
    condition     = one(values(nutanix_images_v2.appliance)).checksum[0].object_type == "sha256" && one(values(nutanix_images_v2.appliance)).checksum[0].hex_digest == "c514a6426c1d6fc2b4a149a0f1d1200956e8488f5f0702629eb722eb99e4f4bf"
    error_message = "Prism Central checks the download against the sha256 of the release."
  }
  assert {
    condition     = one(values(nutanix_images_v2.appliance)).source[0].url_source[0].url == "https://releases.example.com/traefik-appliance-v0.1.0-x86_64.qcow2"
    error_message = "Prism Central downloads the release asset."
  }
  assert {
    condition     = one(values(nutanix_images_v2.appliance)).project_ext_id == "00000000-0000-0000-0000-0000000000d1"
    error_message = "The image is in the project of the VMs at creation: a later update does not change it."
  }
  assert {
    condition     = one(values(nutanix_images_v2.appliance)).cluster_location_ext_ids == tolist(["00000000-0000-0000-0000-000000000001"])
    error_message = "The image is on the cluster of the VMs."
  }
}

run "image_reused_on_checksum_match" {
  command = plan

  override_data {
    target = data.nutanix_images_v2.same_name[0]
    values = {
      images = [{
        ext_id                   = "00000000-0000-0000-0000-0000000000ab"
        name                     = "traefik-appliance-v0.1.0"
        description              = "Uploaded by another set"
        checksum                 = [{ hex_digest = "C514A6426C1D6FC2B4A149A0F1D1200956E8488F5F0702629EB722EB99E4F4BF" }]
        project_ext_id           = "00000000-0000-0000-0000-0000000000d1"
        category_ext_ids         = []
        cluster_location_ext_ids = []
        create_time              = ""
        last_update_time         = ""
        owner_ext_id             = ""
        placement_policy_status  = []
        share_with_all_projects  = false
        size_bytes               = 0
        source                   = []
        type                     = "DISK_IMAGE"
      }]
    }
  }

  assert {
    condition     = length(nutanix_images_v2.appliance) == 0
    error_message = "An image with the same name, checksum and project is reused."
  }
  assert {
    condition     = output.image_ext_id == "00000000-0000-0000-0000-0000000000ab"
    error_message = "The VMs use the image that exists."
  }
}

run "image_created_on_checksum_mismatch" {
  command = plan

  override_data {
    target = data.nutanix_images_v2.same_name[0]
    values = {
      images = [{
        ext_id                   = "00000000-0000-0000-0000-0000000000ab"
        name                     = "traefik-appliance-v0.1.0"
        description              = "Uploaded by another set"
        checksum                 = [{ hex_digest = "0000000000000000000000000000000000000000000000000000000000000001" }]
        project_ext_id           = "00000000-0000-0000-0000-0000000000d1"
        category_ext_ids         = []
        cluster_location_ext_ids = []
        create_time              = ""
        last_update_time         = ""
        owner_ext_id             = ""
        placement_policy_status  = []
        share_with_all_projects  = false
        size_bytes               = 0
        source                   = []
        type                     = "DISK_IMAGE"
      }]
    }
  }

  assert {
    condition     = length(nutanix_images_v2.appliance) == 1
    error_message = "An image with the same name and another checksum is not reused."
  }
}

run "image_of_another_project_not_reused" {
  command = plan

  override_data {
    target = data.nutanix_images_v2.same_name[0]
    values = {
      images = [{
        ext_id                   = "00000000-0000-0000-0000-0000000000ab"
        name                     = "traefik-appliance-v0.1.0"
        description              = "Uploaded by another set"
        checksum                 = [{ hex_digest = "c514a6426c1d6fc2b4a149a0f1d1200956e8488f5f0702629eb722eb99e4f4bf" }]
        project_ext_id           = "00000000-0000-0000-0000-0000000000d9"
        category_ext_ids         = []
        cluster_location_ext_ids = []
        create_time              = ""
        last_update_time         = ""
        owner_ext_id             = ""
        placement_policy_status  = []
        share_with_all_projects  = false
        size_bytes               = 0
        source                   = []
        type                     = "DISK_IMAGE"
      }]
    }
  }

  assert {
    condition     = length(nutanix_images_v2.appliance) == 1
    error_message = "A VM in a project can use only an image of its project."
  }
}

run "own_upload_stays_managed" {
  command = plan

  override_data {
    target = data.nutanix_images_v2.same_name[0]
    values = {
      images = [{
        ext_id                   = "00000000-0000-0000-0000-0000000000ab"
        name                     = "traefik-appliance-v0.1.0"
        description              = "Traefik appliance v0.1.0, uploaded by OpenTofu for the set edge-test"
        checksum                 = [{ hex_digest = "c514a6426c1d6fc2b4a149a0f1d1200956e8488f5f0702629eb722eb99e4f4bf" }]
        project_ext_id           = "00000000-0000-0000-0000-0000000000d1"
        category_ext_ids         = []
        cluster_location_ext_ids = []
        create_time              = ""
        last_update_time         = ""
        owner_ext_id             = ""
        placement_policy_status  = []
        share_with_all_projects  = false
        size_bytes               = 0
        source                   = []
        type                     = "DISK_IMAGE"
      }]
    }
  }

  assert {
    condition     = length(nutanix_images_v2.appliance) == 1
    error_message = "The upload of this set is not a reuse: else the next plan deletes it."
  }
}

run "url_needs_sha256" {
  command = plan

  variables {
    image = { url = "https://releases.example.com/traefik-appliance.qcow2" }
  }

  expect_failures = [var.image]
}

run "sha256_is_hex" {
  command = plan

  variables {
    image = { url = "https://releases.example.com/traefik-appliance.qcow2", sha256 = "not-a-checksum" }
  }

  expect_failures = [var.image]
}

run "ext_id_and_url_refused" {
  command = plan

  variables {
    image = {
      ext_id = "00000000-0000-0000-0000-0000000000aa"
      url    = "https://releases.example.com/traefik-appliance.qcow2"
      sha256 = "c514a6426c1d6fc2b4a149a0f1d1200956e8488f5f0702629eb722eb99e4f4bf"
    }
  }

  expect_failures = [var.image]
}
