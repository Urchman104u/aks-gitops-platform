# ADR 0004: Workload identity and the Secrets Store CSI driver for application secrets

**Status:** Accepted

## Context

Apps need secrets that live in Key Vault. Options: copy them into Kubernetes Secrets by hand or in CI (secret
sprawl, no rotation); store a service principal secret in the cluster (a long-lived credential that can leak); or let
the pod prove who it is and fetch the secret itself.

## Decision

- The cluster's **OIDC issuer** and **workload identity** are enabled.
- Per workload, Terraform (`modules/workload-identity`) creates a **user-assigned managed identity**, a **federated
  identity credential** that trusts exactly `system:serviceaccount:<namespace>:<service-account>` from this cluster's
  issuer, and a **least-privilege role** (`Key Vault Secrets User` on one vault).
- The app's ServiceAccount carries `azure.workload.identity/client-id`. A `SecretProviderClass` tells the AKS-managed
  **Secrets Store CSI driver** which secret to mount, and mirrors it into a Kubernetes Secret, so it can also be used
  as an environment variable.
- Key Vault runs in **RBAC mode** with purge protection. Its firewall denies by default and allows only operator IPs.
  Pods reach it over a **private endpoint** (the `privatelink.vaultcore.azure.net` zone is linked to the VNet).
- Environment-specific IDs (client ID, vault name, tenant) are **not hard-coded**. `scripts/render-workload-env.sh`
  writes them from Terraform outputs into `overlays/dev/azure.env`. Kustomize `replacements` inject them, and the
  generated ConfigMap is marked `local-config` so it never reaches the cluster.

## Consequences

- No client secret exists anywhere: not in Git, CI or the cluster.
- Tokens are short-lived and bound to one service account in one namespace on one cluster.
- Rotation: change the secret in Key Vault and the CSI driver picks it up within two minutes
  (`secret_rotation_interval = "2m"`). Pods that read it as an environment variable need a restart.
- CI checks that every identity Terraform creates has a matching ServiceAccount with the annotation.
