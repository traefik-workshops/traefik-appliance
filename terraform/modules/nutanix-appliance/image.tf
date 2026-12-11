# The image of the version: an image that is in Prism Central (image.ext_id), an
# image with the same name, checksum and project, or a new upload that Prism
# Central downloads and checks against image.sha256.

locals {
  upload     = var.image.url != null
  image_name = "traefik-appliance-${var.appliance_version}"
  # The lookup must not reuse an upload of this set, else the next plan deletes
  # it. The description marks the uploads of this set.
  image_description = "Traefik appliance ${var.appliance_version}, uploaded by OpenTofu for the set ${var.name}"
}

data "nutanix_images_v2" "same_name" {
  count  = local.upload ? 1 : 0
  filter = "name eq '${local.image_name}'"
}

locals {
  reusable_images = local.upload ? sort([
    for i in data.nutanix_images_v2.same_name[0].images : i.ext_id
    if lower(try(i.checksum[0].hex_digest, "")) == lower(var.image.sha256)
    && i.description != local.image_description
    && (var.project_ext_id == null || i.project_ext_id == var.project_ext_id)
  ]) : []
}

resource "nutanix_images_v2" "appliance" {
  for_each = local.upload && length(local.reusable_images) == 0 ? { (lower(var.image.sha256)) = var.image.url } : {}

  name                     = local.image_name
  description              = local.image_description
  type                     = "DISK_IMAGE"
  cluster_location_ext_ids = [var.cluster_ext_id]
  # Prism Central keeps the project of an image only when the creation sets it:
  # a later update returns SUCCEEDED and changes nothing.
  project_ext_id = var.project_ext_id

  source {
    url_source {
      url = each.value
    }
  }

  checksum {
    object_type = "sha256"
    hex_digest  = each.key
  }

  lifecycle {
    # The checksum identifies the image: a mirror of the same file is the same image.
    ignore_changes = [source]
  }
}

locals {
  image_ext_id = (
    !local.upload ? var.image.ext_id :
    length(local.reusable_images) > 0 ? local.reusable_images[0] :
    one(values(nutanix_images_v2.appliance)).id
  )
}
