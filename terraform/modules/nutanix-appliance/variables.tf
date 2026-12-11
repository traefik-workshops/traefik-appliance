variable "name" {
  description = "The name of the set. It is the prefix of the VM names and the name of the anti-affinity policy."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,30}$", var.name))
    error_message = "Use lower case letters, digits and dashes, 2 to 31 characters, starting with a letter."
  }
}

variable "appliance_version" {
  description = "The appliance version: a release tag. The value latest needs allow_latest."
  type        = string

  validation {
    condition     = can(regex("^(latest|v?[0-9]+\\.[0-9]+\\.[0-9]+(-[0-9A-Za-z.-]+)?)$", var.appliance_version))
    error_message = "Give a release tag, such as v0.1.0 or v0.1.0-alpha.1, or latest."
  }
}

variable "allow_latest" {
  description = "Allows appliance_version = latest. A check then shows a warning at each plan, because the version is not pinned."
  type        = bool
  default     = false
}

variable "image" {
  description = "The qcow2 of the version: { url, sha256 } of the release asset, or { ext_id } of an image that is already in Prism Central. Copy sha256 from a release that you trust."
  type = object({
    ext_id = optional(string)
    url    = optional(string)
    sha256 = optional(string)
  })

  validation {
    condition     = (var.image.ext_id == null) != (var.image.url == null)
    error_message = "Give image.ext_id, or image.url with image.sha256."
  }

  validation {
    condition     = var.image.url == null || can(regex("^[0-9A-Fa-f]{64}$", var.image.sha256))
    error_message = "image.url needs image.sha256: 64 hexadecimal characters."
  }
}

variable "vm_count" {
  description = "The number of VMs."
  type        = number
  default     = 2

  validation {
    condition     = var.vm_count >= 1 && floor(var.vm_count) == var.vm_count
    error_message = "Use a whole number, 1 or more."
  }
}

variable "cluster_ext_id" {
  description = "The extId of the AHV cluster."
  type        = string
}

variable "project_ext_id" {
  description = "The extId of the project of the VMs and of the image. Null: no project."
  type        = string
  default     = null
}

variable "subnet_ext_id" {
  description = "The extId of the overlay subnet of the VMs, in the VPC of the session. Its IPAM gives the addresses: a rollout needs 2 × vm_count free addresses, or the old plus the new vm_count when the number changes."
  type        = string
}

variable "category_ext_id" {
  description = "The extId of the category that the load balancer session selects."
  type        = string

  validation {
    condition     = can(regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$", var.category_ext_id))
    error_message = "category_ext_id is the extId (a UUID) of the category, not its name."
  }
}

variable "vm" {
  description = "The size of each VM."
  type = object({
    vcpus         = optional(number, 2)
    memory_mib    = optional(number, 2048)
    disk_size_gib = optional(number, 20)
  })
  default = {}
}

variable "cloud_config" {
  description = "The whole #cloud-config document of the VMs, with the key traefik_appliance. Without a hostname key, the module gives each VM its VM name as host name."
  type        = string
  sensitive   = true

  validation {
    condition     = startswith(var.cloud_config, "#cloud-config\n")
    error_message = "cloud_config starts with the line #cloud-config."
  }

  validation {
    condition     = can(keys(yamldecode(var.cloud_config)))
    error_message = "cloud_config is one YAML document with a mapping at the top level."
  }

  validation {
    condition     = can(regex("^[0-9]+(ms|s|m|h)$", tostring(try(yamldecode(var.cloud_config).traefik_appliance.traefik.shutdown_timeout, "30s"))))
    error_message = "traefik_appliance.traefik.shutdown_timeout is a duration such as 30s, 2m or 1500ms."
  }
}

variable "config_generation" {
  description = "Change this value to replace the set with the same version and parameters, for example to apply a change of the static Traefik configuration."
  type        = string
  default     = ""
}

variable "anti_affinity" {
  description = "Creates a VM anti-affinity policy on the category, so that the VMs run on different hosts when they can."
  type        = bool
  default     = true
}

variable "drain_delay" {
  description = "Seconds to wait after the session no longer lists an old VM, before its ACPI shutdown. Nobody has measured the correct value on Flow yet."
  type        = number
  default     = 25

  validation {
    condition     = var.drain_delay >= 0 && floor(var.drain_delay) == var.drain_delay
    error_message = "drain_delay is a whole number of seconds, 0 or more."
  }
}
