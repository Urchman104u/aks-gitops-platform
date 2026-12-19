# ADR 0005: Entra-only cluster access and a public API server locked to authorized IPs

**Status:** Accepted (lab). Production: private cluster.

## Context

By default AKS issues a static admin kubeconfig (a client certificate) that bypasses Entra ID, cannot be revoked per
user and is easy to leak. The API server endpoint is public by default.

## Decision

- `local_account_disabled = true` with Entra ID integration and **Azure RBAC for Kubernetes authorization**. Every
  `kubectl` call is an Entra identity, subject to Conditional Access and recorded in the `kube-audit-admin` logs that
  are sent to Log Analytics.
- The identity running Terraform gets **Azure Kubernetes Service RBAC Cluster Admin** on the cluster scope. Teams
  would get namespace-scoped roles.
- The API server stays public but is restricted with `authorized_ip_ranges`. The variable is required, validated as
  CIDRs and cannot be empty.
- `run_command_enabled = false`, which removes an alternative path into the cluster.

## Why not a private cluster here

A private API server needs a path into the VNet (VPN, Bastion with a jump box, or a self-hosted runner), which adds cost
and setup that distract from the GitOps story. Argo CD runs inside the cluster, so GitOps works the same either way.
Moving to private is `private_cluster_enabled = true` plus a runner in the VNet. This is listed in the roadmap and in the
Checkov skip list with this reasoning.

## Consequences

- No credential to steal that outlives an Entra session.
- Operators need `kubelogin`. The bootstrap script converts the kubeconfig automatically.
