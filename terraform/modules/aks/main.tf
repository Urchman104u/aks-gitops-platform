# -----------------------------------------------------------------------------
# AKS cluster
#
# Key decisions (see docs/adr for the reasoning):
#   - Entra ID auth with Azure RBAC, local accounts disabled: no static admin
#     kubeconfig exists, every kubectl call is an Entra identity.
#   - Azure CNI Overlay + Cilium data plane and network policy.
#   - OIDC issuer + Workload Identity for pod-to-Azure auth (no secrets).
#   - User-assigned control plane identity, so its VNet permission exists
#     before the cluster is created (no race on first load balancer).
#   - Bring-your-own kubelet identity: its principal ID is known before the
#     cluster exists, so AcrPull can be granted up front and the identity
#     survives a cluster rebuild (no role re-assignment churn).
#   - Auto-upgrade on the patch channel and NodeImage OS updates, both inside
#     a fixed maintenance window.
# -----------------------------------------------------------------------------

locals {
  zones = length(var.zones) > 0 ? var.zones : null
}

resource "azurerm_user_assigned_identity" "control_plane" {
  name                = "id-${var.cluster_name}-control-plane"
  location            = var.location
  resource_group_name = var.resource_group_name
  tags                = var.tags
}

resource "azurerm_role_assignment" "control_plane_network" {
  scope                = var.vnet_id
  role_definition_name = "Network Contributor"
  principal_id         = azurerm_user_assigned_identity.control_plane.principal_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_user_assigned_identity" "kubelet" {
  name                = "id-${var.cluster_name}-kubelet"
  location            = var.location
  resource_group_name = var.resource_group_name
  tags                = var.tags
}

# AKS requires the control plane identity to be able to assign the kubelet
# identity to the node VMSS when a custom kubelet identity is used.
resource "azurerm_role_assignment" "control_plane_kubelet_operator" {
  scope                = azurerm_user_assigned_identity.kubelet.id
  role_definition_name = "Managed Identity Operator"
  principal_id         = azurerm_user_assigned_identity.control_plane.principal_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_kubernetes_cluster" "this" {
  name                              = var.cluster_name
  location                          = var.location
  resource_group_name               = var.resource_group_name
  node_resource_group               = var.node_resource_group_name
  dns_prefix                        = var.dns_prefix
  kubernetes_version                = var.kubernetes_version
  sku_tier                          = var.sku_tier
  automatic_upgrade_channel         = var.automatic_upgrade_channel
  node_os_upgrade_channel           = "NodeImage"
  role_based_access_control_enabled = true
  local_account_disabled            = true
  oidc_issuer_enabled               = true
  workload_identity_enabled         = true
  azure_policy_enabled              = var.azure_policy_enabled
  image_cleaner_enabled             = true
  image_cleaner_interval_hours      = 48
  run_command_enabled               = false
  tags                              = var.tags

  default_node_pool {
    name                         = "system"
    vm_size                      = var.system_node_pool.vm_size
    vnet_subnet_id               = var.system_subnet_id
    zones                        = local.zones
    os_sku                       = "AzureLinux"
    os_disk_size_gb              = 64
    max_pods                     = 110
    auto_scaling_enabled         = true
    min_count                    = var.system_node_pool.min_count
    max_count                    = var.system_node_pool.max_count
    only_critical_addons_enabled = var.dedicated_system_pool
    temporary_name_for_rotation  = "systemtmp"
    node_labels                  = { "platform.io/pool" = "system" }
    tags                         = var.tags

    upgrade_settings {
      max_surge                     = "33%"
      drain_timeout_in_minutes      = 30
      node_soak_duration_in_minutes = 0
    }
  }

  node_provisioning_profile {
    mode = "Manual"
  }

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.control_plane.id]
  }

  kubelet_identity {
    client_id                 = azurerm_user_assigned_identity.kubelet.client_id
    object_id                 = azurerm_user_assigned_identity.kubelet.principal_id
    user_assigned_identity_id = azurerm_user_assigned_identity.kubelet.id
  }

  azure_active_directory_role_based_access_control {
    tenant_id              = var.tenant_id
    admin_group_object_ids = var.admin_group_object_ids
    azure_rbac_enabled     = true
  }

  api_server_access_profile {
    authorized_ip_ranges = var.api_server_authorized_ip_ranges
  }

  network_profile {
    network_plugin      = "azure"
    network_plugin_mode = "overlay"
    network_data_plane  = "cilium"
    network_policy      = "cilium"
    pod_cidr            = var.network.pod_cidr
    service_cidr        = var.network.service_cidr
    dns_service_ip      = var.network.dns_service_ip
    load_balancer_sku   = "standard"
    outbound_type       = "loadBalancer"
  }

  oms_agent {
    log_analytics_workspace_id      = var.log_analytics_workspace_id
    msi_auth_for_monitoring_enabled = true
  }

  key_vault_secrets_provider {
    secret_rotation_enabled  = true
    secret_rotation_interval = "2m"
  }

  maintenance_window_auto_upgrade {
    frequency   = "Weekly"
    interval    = 1
    duration    = 4
    day_of_week = var.maintenance_window.day_of_week
    start_time  = var.maintenance_window.start_time
    utc_offset  = var.maintenance_window.utc_offset
  }

  maintenance_window_node_os {
    frequency   = "Weekly"
    interval    = 1
    duration    = 4
    day_of_week = var.maintenance_window.day_of_week
    start_time  = var.maintenance_window.start_time
    utc_offset  = var.maintenance_window.utc_offset
  }

  lifecycle {
    # The cluster autoscaler owns node counts once the cluster exists.
    ignore_changes = [default_node_pool[0].node_count]
  }

  depends_on = [
    azurerm_role_assignment.control_plane_network,
    azurerm_role_assignment.control_plane_kubelet_operator,
  ]
}

resource "azurerm_kubernetes_cluster_node_pool" "user" {
  count = var.dedicated_system_pool ? 1 : 0

  name                        = "user"
  kubernetes_cluster_id       = azurerm_kubernetes_cluster.this.id
  mode                        = "User"
  vm_size                     = var.user_node_pool.vm_size
  vnet_subnet_id              = var.user_subnet_id
  zones                       = local.zones
  os_sku                      = "AzureLinux"
  os_disk_size_gb             = 64
  max_pods                    = 110
  auto_scaling_enabled        = true
  min_count                   = var.user_node_pool.min_count
  max_count                   = var.user_node_pool.max_count
  temporary_name_for_rotation = "usertmp"
  node_labels                 = { "platform.io/pool" = "user" }
  tags                        = var.tags

  upgrade_settings {
    max_surge                     = "33%"
    drain_timeout_in_minutes      = 30
    node_soak_duration_in_minutes = 0
  }

  lifecycle {
    ignore_changes = [node_count]
  }
}

# Control plane audit logs go to resource-specific tables (AKSAudit,
# AKSAuditAdmin), which are cheaper to query than AzureDiagnostics.
resource "azurerm_monitor_diagnostic_setting" "control_plane" {
  name                           = "diag-${var.cluster_name}"
  target_resource_id             = azurerm_kubernetes_cluster.this.id
  log_analytics_workspace_id     = var.log_analytics_workspace_id
  log_analytics_destination_type = "Dedicated"

  enabled_log {
    category = "kube-audit-admin"
  }

  enabled_log {
    category = "guard"
  }
}
