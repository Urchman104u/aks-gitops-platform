output "client_id" {
  description = "Client ID to put on the service account annotation azure.workload.identity/client-id."
  value       = azurerm_user_assigned_identity.this.client_id
}

output "principal_id" {
  description = "Principal (object) ID of the managed identity."
  value       = azurerm_user_assigned_identity.this.principal_id
}

output "identity_id" {
  description = "Resource ID of the managed identity."
  value       = azurerm_user_assigned_identity.this.id
}

output "subject" {
  description = "Federated credential subject, system:serviceaccount:<namespace>:<name>."
  value       = local.subject
}
