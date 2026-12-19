# Unit tests for the dev environment. Providers are mocked, so these run
# offline with no Azure credentials:
#   terraform init -backend=false && terraform test
#
# Every run uses command = plan, so only values Terraform knows at plan time
# (our configuration, not Azure-generated IDs) are asserted.

mock_provider "azurerm" {
  mock_data "azurerm_client_config" {
    defaults = {
      client_id       = "00000000-0000-0000-0000-000000000001"
      object_id       = "00000000-0000-0000-0000-000000000002"
      tenant_id       = "00000000-0000-0000-0000-000000000003"
      subscription_id = "00000000-0000-0000-0000-000000000004"
    }
  }
}

mock_provider "random" {}

variables {
  api_server_authorized_ip_ranges = ["203.0.113.10/32", "198.51.100.0/28"]
}

# -----------------------------------------------------------------------------
# Secure defaults
# -----------------------------------------------------------------------------
run "cluster_security_defaults" {
  command = plan

  assert {
    condition     = output.aks_config_summary.local_account_disabled == true
    error_message = "Local accounts must be disabled: every kubectl call should be an Entra identity."
  }

  assert {
    condition     = output.aks_config_summary.azure_rbac_enabled == true
    error_message = "Azure RBAC for Kubernetes authorization must be enabled."
  }

  assert {
    condition     = output.aks_config_summary.workload_identity_enabled && output.aks_config_summary.oidc_issuer_enabled
    error_message = "Workload identity and the OIDC issuer must both be enabled."
  }

  assert {
    condition     = output.aks_config_summary.network_plugin_mode == "overlay" && output.aks_config_summary.network_policy == "cilium"
    error_message = "Expected Azure CNI Overlay with Cilium network policy."
  }

  assert {
    condition     = length(output.aks_config_summary.authorized_ip_ranges) == 2
    error_message = "The API server must be restricted to the supplied CIDRs."
  }

  assert {
    condition     = output.aks_config_summary.upgrade_channel == "patch"
    error_message = "Clusters should auto-upgrade on the patch channel by default."
  }
}

run "default_layout_has_dedicated_pools" {
  command = plan

  assert {
    condition     = output.aks_config_summary.user_pool_enabled && output.aks_config_summary.only_critical_addons_enabled
    error_message = "Default layout: tainted system pool plus a separate user pool."
  }
}

run "key_vault_and_registry_hardening" {
  command = plan

  assert {
    condition     = azurerm_key_vault.this.rbac_authorization_enabled && azurerm_key_vault.this.purge_protection_enabled
    error_message = "Key Vault must use RBAC authorization and purge protection."
  }

  assert {
    condition     = azurerm_key_vault.this.network_acls[0].default_action == "Deny"
    error_message = "Key Vault firewall must default to Deny."
  }

  assert {
    condition     = contains(tolist(azurerm_key_vault.this.network_acls[0].ip_rules), "203.0.113.10") && contains(tolist(azurerm_key_vault.this.network_acls[0].ip_rules), "198.51.100.0/28")
    error_message = "A /32 must be stored as a bare IP; wider ranges must keep their prefix."
  }

  assert {
    condition     = azurerm_container_registry.this.admin_enabled == false
    error_message = "The ACR admin user must stay disabled (kubelet identity pulls with AcrPull)."
  }

  assert {
    condition     = azurerm_role_assignment.kubelet_acr_pull.role_definition_name == "AcrPull"
    error_message = "The kubelet identity must get AcrPull, nothing broader."
  }

  assert {
    condition     = azurerm_log_analytics_workspace.this.daily_quota_gb == 1
    error_message = "The lab default must cap Log Analytics ingestion at 1 GB/day."
  }
}

run "workload_identity_is_scoped_to_one_service_account" {
  command = plan

  assert {
    condition     = output.workload_identity_subjects["podinfo"] == "system:serviceaccount:podinfo:podinfo"
    error_message = "The federated credential must trust exactly the podinfo service account."
  }
}

run "only_node_subnets_open_web_ports" {
  command = plan

  assert {
    condition     = length(output.public_web_rule_keys) == 4
    error_message = "Expected 80 and 443 on the two node subnets only."
  }

  assert {
    condition     = length([for key in output.public_web_rule_keys : key if startswith(key, "private_endpoints/")]) == 0
    error_message = "The private endpoint subnet must never allow Internet traffic."
  }
}

run "delivery_pipelines_get_least_privilege" {
  command = plan

  variables {
    delivery_pipelines = {
      orders-api = {
        principal_id = "11111111-2222-3333-4444-555555555555"
        namespaces   = ["orders-api-dev", "orders-api-prod"]
      }
    }
  }

  assert {
    condition     = join(",", output.delivery_namespace_grants) == "orders-api/orders-api-dev,orders-api/orders-api-prod"
    error_message = "Each pipeline must be granted exactly its own namespaces."
  }

  assert {
    condition = alltrue([
      for grant in azurerm_role_assignment.delivery_namespace_writer :
      grant.role_definition_name == "Azure Kubernetes Service RBAC Writer"
    ])
    error_message = "Namespace grants must use AKS RBAC Writer, never Admin or Cluster Admin."
  }

  assert {
    condition     = azurerm_role_assignment.delivery_acr_push["orders-api"].role_definition_name == "AcrPush"
    error_message = "The pipeline needs AcrPush (push and read digests), nothing broader."
  }

  assert {
    condition     = azurerm_role_assignment.delivery_cluster_user["orders-api"].role_definition_name == "Azure Kubernetes Service Cluster User Role"
    error_message = "Cluster User only lets the pipeline fetch a kubeconfig; rights come from the namespace grants."
  }
}

run "no_delivery_pipelines_by_default" {
  command = plan

  assert {
    condition     = length(output.delivery_namespace_grants) == 0 && length(azurerm_role_assignment.delivery_acr_push) == 0
    error_message = "No pipeline should get access unless one is configured."
  }
}

# -----------------------------------------------------------------------------
# Lab layout
# -----------------------------------------------------------------------------
run "lab_layout_uses_a_single_pool" {
  command = plan

  variables {
    dedicated_system_pool = false
  }

  assert {
    condition     = output.aks_config_summary.user_pool_enabled == false
    error_message = "No user pool should be planned in the single-pool lab layout."
  }

  assert {
    condition     = output.aks_config_summary.only_critical_addons_enabled == false
    error_message = "The only pool must accept workloads, so it cannot be tainted critical-only."
  }
}

# -----------------------------------------------------------------------------
# Input validation
# -----------------------------------------------------------------------------
run "rejects_empty_authorized_ranges" {
  command = plan

  variables {
    api_server_authorized_ip_ranges = []
  }

  expect_failures = [var.api_server_authorized_ip_ranges]
}

run "rejects_invalid_cidr" {
  command = plan

  variables {
    api_server_authorized_ip_ranges = ["my-home-ip"]
  }

  expect_failures = [var.api_server_authorized_ip_ranges]
}

run "rejects_bad_workload_name" {
  command = plan

  variables {
    workload = "Platform_Team"
  }

  expect_failures = [var.workload]
}

run "rejects_full_kubernetes_patch_version" {
  command = plan

  variables {
    kubernetes_version = "1.36.2"
  }

  expect_failures = [var.kubernetes_version]
}

run "rejects_pipeline_in_platform_namespace" {
  command = plan

  variables {
    delivery_pipelines = {
      sneaky = {
        principal_id = "11111111-2222-3333-4444-555555555555"
        namespaces   = ["argocd"]
      }
    }
  }

  expect_failures = [var.delivery_pipelines]
}

run "rejects_pipeline_with_bad_principal_id" {
  command = plan

  variables {
    delivery_pipelines = {
      orders-api = {
        principal_id = "my-service-connection"
        namespaces   = ["orders-api-dev"]
      }
    }
  }

  expect_failures = [var.delivery_pipelines]
}
