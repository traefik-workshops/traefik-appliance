variable "name" {
  description = "The name of the set of appliances. The session has this name, and the category is TraefikAppliance=<name>."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,30}$", var.name))
    error_message = "Use lower case letters, digits and dashes, 2 to 31 characters, starting with a letter."
  }
}

variable "vpc_ext_id" {
  description = "The extId of the VPC of the session: the VPC of the subnet of the appliances."
  type        = string
}

variable "vip" {
  description = "The static virtual IP address (VIP) of the session, and the overlay subnet that holds it."
  type = object({
    subnet_ext_id = string
    address       = string
  })

  validation {
    condition     = can(cidrhost("${var.vip.address}/32", 0))
    error_message = "vip.address is an IPv4 address."
  }
}

variable "ports" {
  description = "The ports of the listener and of the targets: the entry point ports of Traefik. Declare all of them now, because a change of the ports replaces the session and the VIP is down during the change. All ports use the same protocol."
  type = list(object({
    protocol = optional(string, "TCP")
    port     = number
  }))

  validation {
    condition     = length(var.ports) > 0
    error_message = "Give at least one port."
  }

  validation {
    condition     = alltrue([for p in var.ports : contains(["TCP", "UDP"], p.protocol)])
    error_message = "The protocol is TCP or UDP."
  }

  validation {
    condition     = length(distinct([for p in var.ports : p.protocol])) <= 1
    error_message = "A session has one protocol: use the same protocol for all ports."
  }

  validation {
    condition     = alltrue([for p in var.ports : p.port >= 1 && p.port <= 65535 && floor(p.port) == p.port])
    error_message = "A port is a whole number from 1 to 65535."
  }

  validation {
    condition     = length(distinct([for p in var.ports : p.port])) == length(var.ports)
    error_message = "Give each port one time only."
  }
}

variable "health" {
  description = "The health check of the targets, in seconds and numbers of checks. The check uses the protocol of the listener."
  type = object({
    interval            = optional(number, 5)
    timeout             = optional(number, 2)
    healthy_threshold   = optional(number, 3)
    unhealthy_threshold = optional(number, 3)
  })
  default = {}
}
