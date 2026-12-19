# -----------------------------------------------------------------------------
# AKS GitOps platform - dev environment
#
#   Resource group
#   ├── VNet: system / user / private-endpoint subnets, NSG per subnet
#   ├── Log Analytics (Container Insights + control plane audit logs)
#   ├── Container registry (kubelet has AcrPull, no admin user)
#   ├── Key Vault (RBAC mode, firewall on, private endpoint for pods)
#   ├── AKS (Entra-only auth, overlay + Cilium, workload identity)
#   └── One workload identity per app, federated to its service account
#
# Everything inside the cluster (Argo CD, gateway, cert-manager, Kyverno and
# the apps) is delivered by GitOps from the gitops/ folder, not by Terraform.
# -----------------------------------------------------------------------------

data "azurerm_client_config" "current" {}

locals {
  name_prefix = "${var.workload}-${var.environment}"
  suffix      = random_string.suffix.result

  tags = merge(
    {
      Environment = var.environment
      ManagedBy   = "Terraform"
      Workload    = var.workload
      Repository  = "aks-gitops-platform"
    },
    var.tags,
  )

  # Key Vault stores a /32 as a bare IP and would show a diff on every plan.
  key_vault_ip_rules = [
    for cidr in var.api_server_authorized_ip_ranges : endswith(cidr, "/32") ? trimsuffix(cidr, "/32") : cidr
  ]
}

# Globally unique names (Key Vault, ACR) need a random suffix.
resource "random_string" "suffix" {
  length  = 5
  upper   = false
  special = false
  numeric = true
}

resource "azurerm_resource_group" "this" {
  name     = "rg-${local.name_prefix}"
  location = var.location
  tags     = local.tags
}

# -----------------------------------------------------------------------------
# Network
# -----------------------------------------------------------------------------
module "network" {
  source = "../../modules/network"

  name_prefix         = local.name_prefix
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  address_space       = var.address_space
  tags                = local.tags

  subnets = {
    aks_system = {
      address_prefix   = var.subnet_prefixes.aks_system
      allow_public_web = true
    }
    aks_user = {
      address_prefix   = var.subnet_prefixes.aks_user
      allow_public_web = true
    }
    private_endpoints = {
      address_prefix = var.subnet_prefixes.private_endpoints
    }
  }
}

# -----------------------------------------------------------------------------
# Observability
# -----------------------------------------------------------------------------
resource "azurerm_log_analytics_workspace" "this" {
  name                = "log-${local.name_prefix}-${local.suffix}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  sku                 = "PerGB2018"
  retention_in_days   = var.log_retention_days
  daily_quota_gb      = var.log_daily_quota_gb
  tags                = local.tags
}

# -----------------------------------------------------------------------------
# Container registry
# -----------------------------------------------------------------------------
resource "azurerm_container_registry" "this" {
  name                = "acr${var.workload}${var.environment}${local.suffix}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  sku                 = var.acr_sku
  admin_enabled       = false
  tags                = local.tags
}

# -----------------------------------------------------------------------------
# Key Vault: operators reach it through the firewall allow-list, pods through
# the private endpoint (the private DNS zone is linked to the cluster VNet).
# -----------------------------------------------------------------------------
# Deliberately no lifecycle.prevent_destroy: this is a disposable lab that is
# torn down with `terraform destroy` after each session. Purge protection still
# guards the vault's contents against accidental deletion.
# tflint-ignore: azurerm_resources_missing_prevent_destroy
resource "azurerm_key_vault" "this" {
  name                          = "kv-${local.name_prefix}-${local.suffix}"
  location                      = azurerm_resource_group.this.location
  resource_group_name           = azurerm_resource_group.this.name
  tenant_id                     = data.azurerm_client_config.current.tenant_id
  sku_name                      = "standard"
  rbac_authorization_enabled    = true
  purge_protection_enabled      = true
  soft_delete_retention_days    = 7
  public_network_access_enabled = true
  tags                          = local.tags

  network_acls {
    default_action = "Deny"
    bypass         = "AzureServices"
    ip_rules       = local.key_vault_ip_rules
  }
}

resource "azurerm_private_dns_zone" "key_vault" {
  name                = "privatelink.vaultcore.azure.net"
  resource_group_name = azurerm_resource_group.this.name
  tags                = local.tags
}

# AzureRM 5.x keys the link on the zone ID (resource_group_name and
# private_dns_zone_name were removed).
resource "azurerm_private_dns_zone_virtual_network_link" "key_vault" {
  name                 = "link-${local.name_prefix}"
  private_dns_zone_id  = azurerm_private_dns_zone.key_vault.id
  virtual_network_id   = module.network.vnet_id
  registration_enabled = false
  tags                 = local.tags
}

resource "azurerm_private_endpoint" "key_vault" {
  name                = "pe-kv-${local.name_prefix}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  subnet_id           = module.network.subnet_ids["private_endpoints"]
  tags                = local.tags

  private_service_connection {
    name                           = "psc-key-vault"
    private_connection_resource_id = azurerm_key_vault.this.id
    subresource_names              = ["vault"]
    is_manual_connection           = false
  }

  private_dns_zone_group {
    name                 = "key-vault"
    private_dns_zone_ids = [azurerm_private_dns_zone.key_vault.id]
  }
}

# -----------------------------------------------------------------------------
# AKS
# -----------------------------------------------------------------------------
module "aks" {
  source = "../../modules/aks"

  cluster_name                    = "aks-${local.name_prefix}"
  location                        = azurerm_resource_group.this.location
  resource_group_name             = azurerm_resource_group.this.name
  node_resource_group_name        = "rg-${local.name_prefix}-nodes"
  dns_prefix                      = local.name_prefix
  kubernetes_version              = var.kubernetes_version
  sku_tier                        = var.sku_tier
  tenant_id                       = data.azurerm_client_config.current.tenant_id
  admin_group_object_ids          = var.admin_group_object_ids
  api_server_authorized_ip_ranges = var.api_server_authorized_ip_ranges
  vnet_id                         = module.network.vnet_id
  system_subnet_id                = module.network.subnet_ids["aks_system"]
  user_subnet_id                  = module.network.subnet_ids["aks_user"]
  dedicated_system_pool           = var.dedicated_system_pool
  system_node_pool                = var.system_node_pool
  user_node_pool                  = var.user_node_pool
  zones                           = var.zones
  network                         = var.kubernetes_network
  log_analytics_workspace_id      = azurerm_log_analytics_workspace.this.id
  tags                            = local.tags
}

# Nodes pull images from ACR with the kubelet identity - no pull secrets.
resource "azurerm_role_assignment" "kubelet_acr_pull" {
  scope                = azurerm_container_registry.this.id
  role_definition_name = "AcrPull"
  principal_id         = module.aks.kubelet_object_id
  principal_type       = "ServicePrincipal"
}

# Local accounts are disabled, so the person (or pipeline) running Terraform
# needs an Azure RBAC role to use kubectl at all.
resource "azurerm_role_assignment" "deployer_cluster_admin" {
  scope                = module.aks.cluster_id
  role_definition_name = "Azure Kubernetes Service RBAC Cluster Admin"
  principal_id         = data.azurerm_client_config.current.object_id
}

# Lets the deployer create the demo secret: az keyvault secret set ...
resource "azurerm_role_assignment" "deployer_key_vault_secrets" {
  scope                = azurerm_key_vault.this.id
  role_definition_name = "Key Vault Secrets Officer"
  principal_id         = data.azurerm_client_config.current.object_id
}

# -----------------------------------------------------------------------------
# Delivery pipelines: least privilege for CI/CD identities
#   - AcrPush on the registry (push the image, read its digest)
#   - Cluster User: download a kubeconfig; it grants no Kubernetes rights
#   - AKS RBAC Writer scoped to the app's own namespaces, so a pipeline can
#     write its ConfigMap and watch its rollout, and nothing else
# Deployments themselves are applied by Argo CD, not by the pipeline.
# -----------------------------------------------------------------------------
locals {
  delivery_namespace_grants = {
    for grant in flatten([
      for app, pipeline in var.delivery_pipelines : [
        for namespace in pipeline.namespaces : {
          key          = "${app}/${namespace}"
          principal_id = pipeline.principal_id
          namespace    = namespace
        }
      ]
    ]) : grant.key => grant
  }
}

resource "azurerm_role_assignment" "delivery_acr_push" {
  for_each = var.delivery_pipelines

  scope                = azurerm_container_registry.this.id
  role_definition_name = "AcrPush"
  principal_id         = each.value.principal_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_role_assignment" "delivery_cluster_user" {
  for_each = var.delivery_pipelines

  scope                = module.aks.cluster_id
  role_definition_name = "Azure Kubernetes Service Cluster User Role"
  principal_id         = each.value.principal_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_role_assignment" "delivery_namespace_writer" {
  for_each = local.delivery_namespace_grants

  scope                = "${module.aks.cluster_id}/namespaces/${each.value.namespace}"
  role_definition_name = "Azure Kubernetes Service RBAC Writer"
  principal_id         = each.value.principal_id
  principal_type       = "ServicePrincipal"
}

# -----------------------------------------------------------------------------
# Workload identities (one per app that needs Azure access)
# -----------------------------------------------------------------------------
module "workload_identity" {
  source   = "../../modules/workload-identity"
  for_each = var.workloads

  name                 = "${local.name_prefix}-${each.key}"
  location             = azurerm_resource_group.this.location
  resource_group_name  = azurerm_resource_group.this.name
  oidc_issuer_url      = module.aks.oidc_issuer_url
  namespace            = each.value.namespace
  service_account_name = each.value.service_account
  tags                 = local.tags

  role_assignments = {
    key_vault_secrets_user = {
      scope                = azurerm_key_vault.this.id
      role_definition_name = "Key Vault Secrets User"
    }
  }
}
