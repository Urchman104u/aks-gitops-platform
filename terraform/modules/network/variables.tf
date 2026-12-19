variable "name_prefix" {
  description = "Prefix used in every resource name, for example aksplat-dev."
  type        = string
}

variable "location" {
  description = "Azure region for the network resources."
  type        = string
}

variable "resource_group_name" {
  description = "Resource group that holds the network resources."
  type        = string
}

variable "address_space" {
  description = "Address space of the virtual network."
  type        = list(string)
}

variable "subnets" {
  description = "Subnets keyed by purpose. allow_public_web opens TCP 80/443 from the Internet on that subnet's NSG."

  type = map(object({
    address_prefix   = string
    allow_public_web = optional(bool, false)
  }))
}

variable "tags" {
  description = "Tags applied to every resource."
  type        = map(string)
  default     = {}
}
