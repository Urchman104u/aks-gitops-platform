# -----------------------------------------------------------------------------
# Workload identity for one Kubernetes service account.
#
# The pod gets a projected service account token signed by the cluster's
# OIDC issuer. Entra ID trusts that issuer for exactly one subject
# (namespace + service account) through the federated credential, and
# swaps the token for an Entra access token. No client secret exists anywhere.
# -----------------------------------------------------------------------------

resource "azurerm_user_assigned_identity" "this" {
  name                = "id-${var.name}"
  location            = var.location
  resource_group_name = var.resource_group_name
  tags                = var.tags
}

resource "azurerm_federated_identity_credential" "this" {
  name                      = "fic-${var.namespace}-${var.service_account_name}"
  user_assigned_identity_id = azurerm_user_assigned_identity.this.id
  audience                  = ["api://AzureADTokenExchange"]
  issuer                    = var.oidc_issuer_url
  subject                   = local.subject
}

resource "azurerm_role_assignment" "this" {
  for_each = var.role_assignments

  scope                = each.value.scope
  role_definition_name = each.value.role_definition_name
  principal_id         = azurerm_user_assigned_identity.this.principal_id
  principal_type       = "ServicePrincipal"
}

locals {
  subject = "system:serviceaccount:${var.namespace}:${var.service_account_name}"
}
