variable "cluster_name" {
  description = "Name of the AKS cluster."
  type        = string
}

variable "location" {
  description = "Azure region for the cluster."
  type        = string
}

variable "resource_group_name" {
  description = "Resource group that holds the cluster resource."
  type        = string
}

variable "node_resource_group_name" {
  description = "Name of the resource group AKS creates for nodes, load balancers and disks. Must not exist yet."
  type        = string
}

variable "dns_prefix" {
  description = "DNS prefix for the API server FQDN."
  type        = string
}

variable "kubernetes_version" {
  description = "Kubernetes minor version alias, for example 1.36. AKS picks the latest GA patch."
  type        = string
}

variable "automatic_upgrade_channel" {
  description = "Cluster auto-upgrade channel: patch, stable, rapid or node-image."
  type        = string
  default     = "patch"

  validation {
    condition     = contains(["patch", "stable", "rapid", "node-image"], var.automatic_upgrade_channel)
    error_message = "automatic_upgrade_channel must be patch, stable, rapid or node-image."
  }
}

variable "sku_tier" {
  description = "AKS control plane tier: Free (no SLA), Standard (SLA) or Premium (SLA + LTS)."
  type        = string
}

variable "tenant_id" {
  description = "Microsoft Entra tenant used for cluster authentication."
  type        = string
}

variable "admin_group_object_ids" {
  description = "Entra group object IDs that get cluster-admin. Can be empty when Azure RBAC role assignments are used instead."
  type        = list(string)
  default     = []
}

variable "api_server_authorized_ip_ranges" {
  description = "Public CIDRs allowed to reach the Kubernetes API server."
  type        = list(string)
}

variable "vnet_id" {
  description = "ID of the VNet the cluster joins. The control plane identity gets Network Contributor on it."
  type        = string
}

variable "system_subnet_id" {
  description = "Subnet for the system node pool."
  type        = string
}

variable "user_subnet_id" {
  description = "Subnet for the user node pool. Ignored when dedicated_system_pool is false."
  type        = string
  default     = null
}

variable "dedicated_system_pool" {
  description = "true = system pool runs only critical add-ons and a separate user pool runs workloads. false = one pool runs everything (cheapest lab setup)."
  type        = bool
  default     = true
}

variable "system_node_pool" {
  description = "Size and autoscaler bounds of the system node pool."

  type = object({
    vm_size   = string
    min_count = number
    max_count = number
  })
}

variable "user_node_pool" {
  description = "Size and autoscaler bounds of the user node pool."

  type = object({
    vm_size   = string
    min_count = number
    max_count = number
  })
}

variable "zones" {
  description = "Availability zones for the node pools. Empty list = no zone pinning."
  type        = list(string)
  default     = []
}

variable "network" {
  description = "Overlay pod CIDR and service CIDR. Neither may overlap the VNet or anything it peers with."

  type = object({
    pod_cidr       = string
    service_cidr   = string
    dns_service_ip = string
  })
}

variable "log_analytics_workspace_id" {
  description = "Log Analytics workspace for Container Insights and control plane logs."
  type        = string
}

variable "azure_policy_enabled" {
  description = "Enable the Azure Policy add-on (Gatekeeper). Off by default because Kyverno handles in-cluster policy."
  type        = bool
  default     = false
}

variable "maintenance_window" {
  description = "Weekly window used for both cluster auto-upgrades and node OS image updates."

  type = object({
    day_of_week = string
    start_time  = string
    utc_offset  = string
  })

  default = {
    day_of_week = "Sunday"
    start_time  = "02:00"
    utc_offset  = "+01:00"
  }
}

variable "tags" {
  description = "Tags applied to every resource."
  type        = map(string)
  default     = {}
}
