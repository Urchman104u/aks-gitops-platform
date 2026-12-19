variable "name" {
  description = "Base name for the managed identity, for example aksplat-dev-podinfo."
  type        = string
}

variable "location" {
  description = "Azure region for the managed identity."
  type        = string
}

variable "resource_group_name" {
  description = "Resource group that holds the managed identity."
  type        = string
}

variable "oidc_issuer_url" {
  description = "OIDC issuer URL of the AKS cluster that will present tokens."
  type        = string
}

variable "namespace" {
  description = "Kubernetes namespace of the service account."
  type        = string
}

variable "service_account_name" {
  description = "Kubernetes service account that may use this identity."
  type        = string
}

variable "role_assignments" {
  description = "Azure RBAC roles to grant the identity, keyed by a stable name."

  type = map(object({
    scope                = string
    role_definition_name = string
  }))

  default = {}
}

variable "tags" {
  description = "Tags applied to every resource."
  type        = map(string)
  default     = {}
}
