output "cluster_id" {
  description = "ID of the AKS cluster."
  value       = azurerm_kubernetes_cluster.this.id
}

output "cluster_name" {
  description = "Name of the AKS cluster."
  value       = azurerm_kubernetes_cluster.this.name
}

output "oidc_issuer_url" {
  description = "OIDC issuer URL used by workload identity federation."
  value       = azurerm_kubernetes_cluster.this.oidc_issuer_url
}

output "kubelet_object_id" {
  description = "Object ID of the kubelet identity (used for AcrPull)."
  value       = azurerm_kubernetes_cluster.this.kubelet_identity[0].object_id
}

output "node_resource_group" {
  description = "Resource group AKS manages for nodes and load balancers."
  value       = azurerm_kubernetes_cluster.this.node_resource_group
}

output "control_plane_identity_principal_id" {
  description = "Principal ID of the user-assigned control plane identity."
  value       = azurerm_user_assigned_identity.control_plane.principal_id
}

output "config_summary" {
  description = "Security-relevant settings as planned. Used by terraform test assertions."

  value = {
    local_account_disabled       = azurerm_kubernetes_cluster.this.local_account_disabled
    workload_identity_enabled    = azurerm_kubernetes_cluster.this.workload_identity_enabled
    oidc_issuer_enabled          = azurerm_kubernetes_cluster.this.oidc_issuer_enabled
    azure_rbac_enabled           = azurerm_kubernetes_cluster.this.azure_active_directory_role_based_access_control[0].azure_rbac_enabled
    network_plugin_mode          = azurerm_kubernetes_cluster.this.network_profile[0].network_plugin_mode
    network_policy               = azurerm_kubernetes_cluster.this.network_profile[0].network_policy
    authorized_ip_ranges         = azurerm_kubernetes_cluster.this.api_server_access_profile[0].authorized_ip_ranges
    only_critical_addons_enabled = azurerm_kubernetes_cluster.this.default_node_pool[0].only_critical_addons_enabled
    user_pool_enabled            = length(azurerm_kubernetes_cluster_node_pool.user) == 1
    upgrade_channel              = azurerm_kubernetes_cluster.this.automatic_upgrade_channel
  }
}
