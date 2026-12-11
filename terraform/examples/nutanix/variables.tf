variable "name" {
  description = "The name of the set: the prefix of the VM names, the value of the category, and the name of the session."
  type        = string
  default     = "edge"
}

variable "appliance_version" {
  description = "The release tag of the appliance."
  type        = string
}

variable "image" {
  description = "{ url, sha256 } of the qcow2 of the release, or { ext_id } of an image in Prism Central."
  type = object({
    ext_id = optional(string)
    url    = optional(string)
    sha256 = optional(string)
  })
}

variable "vm_count" {
  description = "The number of appliance VMs."
  type        = number
  default     = 2
}

variable "cluster_ext_id" {
  description = "The extId of the AHV cluster."
  type        = string
}

variable "project_ext_id" {
  description = "The extId of the project of the VMs and of the image, or null."
  type        = string
  default     = null
}

variable "subnet_ext_id" {
  description = "The extId of the overlay subnet of the VMs. The session goes in the VPC of this subnet."
  type        = string
}

variable "vip" {
  description = "The virtual IP address (VIP) of the session, and the extId of the subnet that holds it."
  type = object({
    subnet_ext_id = string
    address       = string
  })
}

variable "ports" {
  description = "All the entry point ports of Traefik. Declare all of them now: a change replaces the session, and the VIP is down during the change."
  type = list(object({
    protocol = optional(string, "TCP")
    port     = number
  }))
  default = [{ port = 443 }]
}

variable "cloud_config_file" {
  description = "The path of the #cloud-config document of the appliances."
  type        = string
  default     = "cloud-config.yaml"
}

variable "config_generation" {
  description = "Change it to replace the set with the same version."
  type        = string
  default     = ""
}

variable "drain_delay" {
  description = "Seconds from the moment no session lists an old VM to its shutdown."
  type        = number
  default     = 25
}
