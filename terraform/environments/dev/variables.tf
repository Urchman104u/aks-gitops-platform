variable "subscription_id" {
  description = "Azure subscription ID. Leave null to use ARM_SUBSCRIPTION_ID or the Azure CLI default."
  type        = string
  default     = null
}

variable "location" {
  description = "Azure region."
  type        = string
  default     = "westeurope"
}

variable "environment" {
  description = "Environment name, used in resource names and tags."
  type        = string
  default     = "dev"

  validation {
    condition     = contains(["dev", "test", "prod"], var.environment)
    error_message = "environment must be dev, test or prod."
  }
}

variable "workload" {
  description = "Short workload name used in resource names. 3-10 lowercase letters or digits, starting with a letter."
  type        = string
  default     = "aksplat"

  validation {
    condition     = can(regex("^[a-z][a-z0-9]{2,9}$", var.workload))
    error_message = "workload must be 3-10 lowercase letters or digits and start with a letter (it is used in Key Vault and ACR names)."
  }
}

variable "kubernetes_version" {
  description = "Kubernetes minor version alias. AKS picks the latest GA patch and the patch channel keeps it current."
  type        = string
  default     = "1.36"

  validation {
    condition     = can(regex("^1\\.[0-9]+$", var.kubernetes_version))
    error_message = "kubernetes_version must be a minor version alias such as 1.36."
  }
}

variable "sku_tier" {
  description = "AKS control plane tier. Free for labs, Standard (99.95% SLA) for anything real."
  type        = string
  default     = "Free"

  validation {
    condition     = contains(["Free", "Standard", "Premium"], var.sku_tier)
    error_message = "sku_tier must be Free, Standard or Premium."
  }
}

variable "api_server_authorized_ip_ranges" {
  description = "Your public IP(s) in CIDR form, for example [\"203.0.113.10/32\"]. Only these can reach the Kubernetes API and the Key Vault data plane."
  type        = list(string)

  validation {
    condition     = length(var.api_server_authorized_ip_ranges) > 0
    error_message = "Provide at least one CIDR. An empty list would leave the API server open to the whole Internet."
  }

  validation {
    condition     = alltrue([for cidr in var.api_server_authorized_ip_ranges : can(cidrhost(cidr, 0))])
    error_message = "Every entry must be a valid CIDR, for example 203.0.113.10/32."
  }
}

variable "admin_group_object_ids" {
  description = "Optional Entra group object IDs that get cluster-admin. The identity running Terraform is always granted access."
  type        = list(string)
  default     = []
}

variable "dedicated_system_pool" {
  description = "true = separate system and user node pools (production layout). false = one pool for everything (cheapest lab, fits a 4 vCPU quota)."
  type        = bool
  default     = true
}

variable "system_node_pool" {
  description = "VM size and autoscaler bounds of the system node pool."

  type = object({
    vm_size   = string
    min_count = number
    max_count = number
  })

  default = {
    vm_size   = "Standard_D2s_v5"
    min_count = 1
    max_count = 3
  }
}

variable "user_node_pool" {
  description = "VM size and autoscaler bounds of the user node pool."

  type = object({
    vm_size   = string
    min_count = number
    max_count = number
  })

  default = {
    vm_size   = "Standard_D2s_v5"
    min_count = 1
    max_count = 3
  }
}

variable "zones" {
  description = "Availability zones for node pools, for example [\"1\", \"2\", \"3\"]. Empty = no zone pinning (works in every region)."
  type        = list(string)
  default     = []
}

variable "address_space" {
  description = "VNet address space."
  type        = list(string)
  default     = ["10.40.0.0/16"]
}

variable "subnet_prefixes" {
  description = "Address prefixes of the three subnets."

  type = object({
    aks_system        = string
    aks_user          = string
    private_endpoints = string
  })

  default = {
    aks_system        = "10.40.0.0/24"
    aks_user          = "10.40.1.0/24"
    private_endpoints = "10.40.2.0/27"
  }
}

variable "kubernetes_network" {
  description = "Overlay pod CIDR, service CIDR and DNS service IP. Must not overlap the VNet."

  type = object({
    pod_cidr       = string
    service_cidr   = string
    dns_service_ip = string
  })

  default = {
    pod_cidr       = "192.168.0.0/16"
    service_cidr   = "172.16.0.0/16"
    dns_service_ip = "172.16.0.10"
  }
}

variable "acr_sku" {
  description = "Container registry SKU. Basic is enough for a lab."
  type        = string
  default     = "Basic"

  validation {
    condition     = contains(["Basic", "Standard", "Premium"], var.acr_sku)
    error_message = "acr_sku must be Basic, Standard or Premium."
  }
}

variable "log_retention_days" {
  description = "Log Analytics retention in days."
  type        = number
  default     = 30
}

variable "log_daily_quota_gb" {
  description = "Daily ingestion cap for Log Analytics in GB. A cost guard for labs; use -1 for no cap."
  type        = number
  default     = 1
}

variable "workloads" {
  description = "Workloads that get an Entra workload identity, keyed by name. Each gets Key Vault Secrets User on the platform Key Vault."

  type = map(object({
    namespace       = string
    service_account = string
  }))

  default = {
    podinfo = {
      namespace       = "podinfo"
      service_account = "podinfo"
    }
  }
}

variable "delivery_pipelines" {
  description = <<-EOT
    CI/CD identities that deliver apps to this cluster, keyed by app name. principal_id is the
    object ID of the pipeline's identity (for example the service principal behind an Azure DevOps
    workload identity federation service connection). Each pipeline gets AcrPush on the registry,
    Cluster User (to fetch a kubeconfig) and AKS RBAC Writer scoped to its own namespaces only.
  EOT

  type = map(object({
    principal_id = string
    namespaces   = list(string)
  }))
  default = {}

  validation {
    condition = alltrue([
      for pipeline in values(var.delivery_pipelines) :
      can(regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$", pipeline.principal_id))
    ])
    error_message = "principal_id must be an Entra object ID (a lowercase GUID)."
  }

  validation {
    condition = alltrue(flatten([
      for pipeline in values(var.delivery_pipelines) : [
        for namespace in pipeline.namespaces :
        can(regex("^[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?$", namespace)) && !contains([
          "default", "kube-system", "kube-public", "kube-node-lease", "argocd", "cert-manager",
          "envoy-gateway-system", "gateway-system", "kyverno",
        ], namespace)
      ]
    ])) && alltrue([for pipeline in values(var.delivery_pipelines) : length(pipeline.namespaces) > 0])
    error_message = "Each pipeline needs at least one namespace; names must be DNS labels and never a platform namespace."
  }
}

variable "tags" {
  description = "Extra tags merged into the default tags."
  type        = map(string)
  default     = {}
}
