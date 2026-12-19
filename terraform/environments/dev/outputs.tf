output "resource_group_name" {
  description = "Resource group holding the platform."
  value       = azurerm_resource_group.this.name
}

output "cluster_name" {
  description = "AKS cluster name."
  value       = module.aks.cluster_name
}

output "node_resource_group" {
  description = "Resource group AKS manages for nodes and load balancers."
  value       = module.aks.node_resource_group
}

output "oidc_issuer_url" {
  description = "Cluster OIDC issuer URL."
  value       = module.aks.oidc_issuer_url
}

output "tenant_id" {
  description = "Entra tenant ID (used by the SecretProviderClass)."
  value       = data.azurerm_client_config.current.tenant_id
}

output "key_vault_name" {
  description = "Platform Key Vault name."
  value       = azurerm_key_vault.this.name
}

output "acr_login_server" {
  description = "Login server of the container registry, for example acraksplatdevab12c.azurecr.io."
  value       = azurerm_container_registry.this.login_server
}

output "acr_name" {
  description = "Registry name, as the delivery pipeline's containerRegistry parameter expects it."
  value       = azurerm_container_registry.this.name
}

output "delivery_namespace_grants" {
  description = "Namespaces each delivery pipeline may write to, as app/namespace keys."
  value       = sort(keys(local.delivery_namespace_grants))
}

output "workload_identity_client_ids" {
  description = "Client ID per workload, for the azure.workload.identity/client-id service account annotation."
  value       = { for name, identity in module.workload_identity : name => identity.client_id }
}

output "workload_identity_subjects" {
  description = "Federated credential subject per workload."
  value       = { for name, identity in module.workload_identity : name => identity.subject }
}

output "public_web_rule_keys" {
  description = "NSG rules that open 80/443 to the Internet, as subnet/rule."
  value       = module.network.public_web_rule_keys
}

output "aks_config_summary" {
  description = "Security-relevant cluster settings."
  value       = module.aks.config_summary
}

output "get_credentials_command" {
  description = "Run this, then kubelogin convert-kubeconfig -l azurecli."
  value       = "az aks get-credentials --resource-group ${azurerm_resource_group.this.name} --name ${module.aks.cluster_name} --overwrite-existing"
}
